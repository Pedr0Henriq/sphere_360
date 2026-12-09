"""Check a Sphere360 session exported with adb run-as. Uses only stdlib."""

import argparse
import json
import math
import struct
from pathlib import Path


def read_report(directory, name, required=True):
    path = directory / name
    if not required and not path.is_file():
        return {}
    return json.loads(path.read_text())


def records(directory, name):
    with (directory / name).open() as stream:
        return [json.loads(line) for line in stream]


def increasing(samples):
    return all(a < b for a, b in zip(samples, samples[1:]))


def png_dimensions(path):
    with path.open("rb") as stream:
        header = stream.read(24)
    if len(header) != 24 or header[:8] != b"\x89PNG\r\n\x1a\n" or header[12:16] != b"IHDR":
        raise ValueError(f"PNG inválido em {path}")
    return struct.unpack(">II", header[16:24])


def summarize(directory, require_panorama):
    session = read_report(directory, "session.json")
    video = read_report(directory, "video_capture_report.json")
    camera = read_report(directory, "camera_calibration_report.json")
    frames = records(directory, "camera_frames.ndjson")
    pts = records(directory, "video_pts.ndjson")
    sensors = records(directory, "sensors.ndjson")
    keyframes = read_report(directory, "keyframe_selection_report.json", False)
    pose = read_report(directory, "pose_graph_report.json", False)
    panorama = read_report(directory, "panorama_report.json", require_panorama)
    errors = []

    def check(condition, failure):
        if not condition:
            errors.append(failure)

    check(session.get("captureMode") == "video", "Modo da sessão diferente de vídeo.")
    check((directory / "capture.mp4").stat().st_size > 0, "Vídeo vazio.")
    check(bool(pts) and len(pts) == video.get("frameCount") == session.get("frameCount"), "Contagem de PTS incoerente.")
    check(increasing([frame["ptsUs"] for frame in pts]), "PTS não estritamente crescentes.")
    check(video.get("cameraResultCount") == len(frames), "Contagem de exposições incoerente.")
    exposures = {frame["sensorTimestampNanos"]: frame["centerExposureNanos"] for frame in frames}
    matched = [frame for frame in pts if frame["sensorTimestampNanos"] is not None]
    check(len(matched) == video.get("matchedCameraTimestamps"), "Contagem de associações PTS/exposição incoerente.")
    for frame in matched:
        exposure = frame["sensorTimestampNanos"]
        check(exposure in exposures and frame["centerExposureNanos"] == exposures.get(exposure),
              f"Exposição ausente ou divergente no PTS {frame['ptsUs']}.")
        check(abs(frame["encoderPtsUs"] * 1000 - exposure) < 1000,
              f"PTS do encoder diverge da exposição no PTS {frame['ptsUs']}.")
    for kind, counter in (("orientation", "orientationSamples"), ("gyroscope", "gyroscopeSamples")):
        sequence = [sample for sample in sensors if sample["type"] == kind]
        check(len(sequence) == video.get(counter), f"Contagem divergente para {kind}.")
        check(increasing([sample["timestampNanos"] for sample in sequence]), f"Timestamps fora de ordem para {kind}.")
        if kind == "orientation":
            check(all(abs(math.hypot(*(sample[axis] for axis in "wxyz")) - 1) <= 1e-3 for sample in sequence),
                  "Quaternion de orientação fora da tolerância de normalização.")
    if session.get("coverageComplete"):
        check(video.get("synchronizationReliable") and video.get("geometryStable"), "Sessão completa com calibração ou relógios inconclusivos.")
        check(all(all(row) for row in session.get("visitedAzimuthBins", [])), "Voltas incompletas.")
    if keyframes:
        check(keyframes["encodedFrames"] == len(pts), "Relatório de frames aponta outra gravação.")
        check(keyframes["analyzedFrames"] <= keyframes["decodedFrames"], "Mais frames analisados do que decodificados.")
        check(keyframes["compositionCandidates"] <= 96, "Limite de frames para composição excedido.")
    if panorama:
        check(png_dimensions(directory / "coverage_mask.png") == (2048, 1024), "Máscara final com dimensões inesperadas.")
        check(png_dimensions(directory / "overlap_map.png") == png_dimensions(directory / "seam_map.png"),
              "Mapas de sobreposição e costura incompatíveis.")
        with (directory / "panorama.jpg").open("rb") as stream:
            check(b'GPano:ProjectionType="equirectangular"' in stream.read(65536), "Metadados GPano ausentes.")
        check(panorama.get("width") == 2048 and panorama.get("height") == 1024, "Dimensões inesperadas.")
        if panorama.get("resultType") == "sensor_diagnostic":
            check(panorama.get("geometricallyValidated") is False and
                  panorama.get("orientationSource") == "original_sensors" and panorama.get("warnings"),
                  "Panorama de diagnóstico sem identificação explícita.")
        else:
            check(pose.get("status") == "refined" and pose.get("loopEdges", 0) > 0 and
                  pose.get("globallyValidated") is True, "Refinamento global não validado.")
    return {
        "session": session.get("id"),
        "cameraId": camera["selected"]["cameraId"],
        "captureSeconds": video.get("durationUs", 0) / 1e6,
        "measuredFps": video.get("measuredFps"),
        "geometryStable": video.get("geometryStable"),
        "synchronizationReliable": video.get("synchronizationReliable"),
        "acquisitionCoverageComplete": session.get("coverageComplete"),
        "compositionCoveragePercent": panorama.get("sphericalCoveragePercent"),
        "loopResidualAfterDegrees": pose.get("loopResidualAfterDegrees"),
        "captureFovModel": camera.get("videoCalibration"),
        "processingMs": keyframes.get("processingTimeMs"),
        "compositionMs": panorama.get("processingTimeMs"),
        "sampledProcessNativeHeapPeakBytes": keyframes.get("sampledProcessNativeHeapPeakBytes"),
        "errors": errors,
    }


def historical(directory, expected):
    manifest = read_report(directory, "session.json")
    if manifest.get("capturePlanId") != expected:
        raise ValueError(f"{directory} não contém uma sessão {expected}.")
    report = read_report(directory, "panorama_report.json")
    return {
        "plan": expected,
        "frames": len(manifest.get("frames", [])),
        "width": report.get("width"),
        "height": report.get("height"),
        "projectedPixelPercent": report.get("projectedPixelPercent"),
        "note": "A fração de pixels projetados não equivale à cobertura ponderada por área esférica.",
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("session", type=Path)
    parser.add_argument("--require-panorama", action="store_true")
    parser.add_argument("--compact13", type=Path)
    parser.add_argument("--structured16", type=Path)
    args = parser.parse_args()
    summary = summarize(args.session, args.require_panorama)
    summary["historical"] = [
        historical(path, name)
        for path, name in ((args.compact13, "compact13"), (args.structured16, "structured16"))
        if path
    ]
    print(json.dumps(summary, indent=2, ensure_ascii=False))
    return bool(summary["errors"])


if __name__ == "__main__":
    raise SystemExit(main())
