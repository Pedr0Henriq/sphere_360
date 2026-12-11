"""Inspect missing temporal edges against the original gyroscope and video.

Usage: python tool/diagnose_video_pose_gaps.py SESSION --report REPORT
OpenCV is optional; when installed, the script also measures ORB correspondences.
This tool does not change session files or assert that a visual pair is a valid
rotation constraint: an adequate number of matches still requires geometry checks.
"""

import argparse
import bisect
import json
import math
from pathlib import Path


def read_ndjson(path):
    with path.open(encoding="utf-8") as source:
        return [json.loads(line) for line in source if line.strip()]


def angle(q, r):
    dot = abs(sum(a * b for a, b in zip(q, r))) / (math.hypot(*q) * math.hypot(*r))
    return math.degrees(2 * math.acos(min(1.0, max(0.0, dot))))


def slerp(q, r, t):
    q = [v / math.hypot(*q) for v in q]
    r = [v / math.hypot(*r) for v in r]
    dot = sum(a*b for a,b in zip(q,r))
    if dot < 0:
        r = [-v for v in r]; dot = -dot
    if dot > .9995:
        result = [a+t*(b-a) for a,b in zip(q,r)]
    else:
        theta = math.acos(min(1.0,dot))
        result = [(math.sin((1-t)*theta)*a + math.sin(t*theta)*b)/math.sin(theta) for a,b in zip(q,r)]
    return [v/math.hypot(*result) for v in result]


def visual_pair(capture, start, end, cv2):
    images = []
    for pts in (start, end):
        capture.set(cv2.CAP_PROP_POS_MSEC, pts / 1000)
        ok, frame = capture.read()
        if not ok:
            return {"error": "frame_decode_failed"}
        image = cv2.cvtColor(cv2.resize(frame, (1280, 720)), cv2.COLOR_BGR2GRAY)
        images.append(image)
    orb = cv2.ORB_create(1200, scaleFactor=1.2, nlevels=16)
    ka, da = orb.detectAndCompute(images[0], None)
    kb, db = orb.detectAndCompute(images[1], None)
    result = {"features": [len(ka), len(kb)], "ratioMatches": 0}
    if da is None or db is None or len(db) < 2:
        return result
    sets = cv2.BFMatcher(cv2.NORM_HAMMING).knnMatch(da, db, k=2)
    result["ratioMatches"] = sum(
        len(pair) == 2 and pair[0].distance < .76 * pair[1].distance
        for pair in sets
    )
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("session", type=Path)
    parser.add_argument("--report", type=Path, help="pose_graph_report.json (defaults to session copy)")
    args = parser.parse_args()
    report = json.loads((args.report or args.session / "pose_graph_report.json").read_text())
    poses = report["poses"]
    accepted = {(edge["from"], edge["to"]) for edge in report["edgeDiagnostics"]
                if edge["kind"].startswith("temporal")}
    timeline = read_ndjson(args.session / "video_pts.ndjson")
    by_pts = {record["ptsUs"]: record for record in timeline}
    pts_keys = sorted(by_pts)
    raw = read_ndjson(args.session / "sensors.ndjson")
    orientations = sorted((sample for sample in raw if sample["type"] == "orientation"), key=lambda x: x["timestampNanos"])
    orientation_times = [sample["timestampNanos"] for sample in orientations]
    gyros = sorted((sample for sample in raw if sample["type"] == "gyroscope"), key=lambda x: x["timestampNanos"])
    gyro_times = [sample["timestampNanos"] for sample in gyros]
    try:
        import cv2
    except ImportError:
        cv2 = None
    capture = cv2.VideoCapture(str(args.session / "capture.mp4")) if cv2 else None
    gaps = []
    anomalous_orientation_steps = []
    for i in range(len(poses) - 1):
        missing_edge = (i, i + 1) not in accepted
        a, b = poses[i:i + 2]
        # The camera timeline has a few microseconds of container offset.
        frames = []
        for pose in (a, b):
            target = pose["ptsUs"]
            position = bisect.bisect_left(pts_keys, target)
            nearest = min(pts_keys[max(0, position - 1):min(len(pts_keys), position + 1)],
                          key=lambda pts: abs(pts - target))
            if abs(nearest - target) > 10000:
                raise ValueError(f"No camera timestamp near PTS {target}")
            frames.append(by_pts[nearest])
        lo, hi = (frame["centerExposureNanos"] for frame in frames)
        first = bisect.bisect_left(gyro_times, lo)
        last = bisect.bisect_right(gyro_times, hi)
        samples = gyros[first:last]
        gyro_degrees = (sum(sample["angularVelocityDegreesPerSecond"] for sample in samples)
                        / len(samples) * (hi - lo) / 1e9 if samples else None)
        sensor_degrees = angle(a["quaternion"], b["quaternion"])
        anomaly = gyro_degrees is not None and sensor_degrees > gyro_degrees + 5
        if anomaly:
            anomalous_orientation_steps.append(i)
        if not missing_edge:
            continue
        gap = {"fromNode": i, "toNode": i + 1, "fromPtsUs": a["ptsUs"],
               "toPtsUs": b["ptsUs"], "elapsedMs": (hi - lo) / 1e6,
               "orientationDeltaDegrees": sensor_degrees,
               "gyroMeanSpeedTimesDurationDegrees": gyro_degrees,
               "orientationExceedsGyroEstimateBy5Degrees": anomaly}
        brackets = []
        for pose, time in zip((a,b), (lo,hi)):
            pos = bisect.bisect_left(orientation_times, time)
            before, after = orientations[pos - 1], orientations[pos]
            reconstructed = slerp([before[c] for c in "wxyz"], [after[c] for c in "wxyz"],
                                  (time-before["timestampNanos"])/(after["timestampNanos"]-before["timestampNanos"]))
            brackets.append({"interpolatedPoseReproductionErrorDegrees": angle(reconstructed,pose["quaternion"]),
                             "exposureNanos": time, "beforeNanos": before["timestampNanos"],
                             "afterNanos": after["timestampNanos"],
                             "bracketGapMs": (after["timestampNanos"] - before["timestampNanos"]) / 1e6})
        raw_steps = []
        begin = max(1, bisect.bisect_left(orientation_times, lo))
        finish = min(len(orientations), bisect.bisect_right(orientation_times, hi) + 1)
        for pos in range(begin, finish):
            before, after = orientations[pos - 1:pos + 1]
            raw_steps.append({"beforeNanos": before["timestampNanos"], "afterNanos": after["timestampNanos"],
                              "elapsedMs": (after["timestampNanos"] - before["timestampNanos"]) / 1e6,
                              "deltaDegrees": angle([before[c] for c in "wxyz"], [after[c] for c in "wxyz"]),
                              "beforeAccuracy": before.get("accuracy"), "afterAccuracy": after.get("accuracy")})
        gap["interpolationBrackets"] = brackets
        gap["largestRawOrientationStep"] = max(raw_steps, key=lambda x: x["deltaDegrees"], default=None)
        gap["encoderPtsOffsetUs"] = [frame["ptsUs"] - pose["ptsUs"] for frame, pose in zip(frames, (a, b))]
        if capture and capture.isOpened():
            gap["visual"] = visual_pair(capture, frames[0]["ptsUs"], frames[1]["ptsUs"], cv2)
        gaps.append(gap)
    if capture:
        capture.release()
    print(json.dumps({"note": "Gyro mean speed is a sampled approximation, not a rotation estimate. ORB matches are not validated edges.",
                      "anomalousOrientationStepNodes": anomalous_orientation_steps,
                      "missingTemporalEdges": gaps}, indent=2))


if __name__ == "__main__":
    main()
