#!/usr/bin/env python3
"""Reproduce the external sphere_py pipeline in raw and corrected modes."""

from __future__ import annotations

import argparse
import itertools
import json
import math
from pathlib import Path

import numpy as np
from PIL import Image, ImageOps

from equirectangular_stitcher import load_session


def _deps():
    try:
        import cv2
        from scipy.optimize import least_squares
        from scipy.spatial.transform import Rotation
    except ImportError as error:
        raise SystemExit("Instale opencv-python, scipy, numpy e pillow no ambiente virtual") from error
    return cv2, least_squares, Rotation


def _prepare(path: Path, mode: str, cv2):
    if mode == "corrected":
        with Image.open(path) as source:
            rgb = np.asarray(ImageOps.exif_transpose(source).convert("RGB"))
        return cv2.cvtColor(rgb, cv2.COLOR_RGB2BGR), cv2.cvtColor(rgb, cv2.COLOR_RGB2GRAY)
    image = cv2.imread(str(path), cv2.IMREAD_COLOR)
    return image, cv2.cvtColor(image, cv2.COLOR_BGR2GRAY)


def run_variant(session, mode: str, output: Path, width: int, height: int):
    cv2, least_squares, Rotation = _deps()
    output.mkdir(parents=True, exist_ok=True)
    images = []
    grays = []
    for frame in session.frames:
        image, gray = _prepare(frame.path, mode, cv2)
        images.append(image)
        grays.append(gray)

    if mode == "corrected":
        image_width, image_height = images[0].shape[1], images[0].shape[0]
        model_width, model_height = image_width, image_height
    else:
        # This intentionally mirrors sphere_py: portrait intrinsics are used
        # while cv2.imread retains the raw EXIF-tagged buffer.
        model_width, model_height = 2448, 3264
        image_width, image_height = images[0].shape[1], images[0].shape[0]
    fx = model_width / (2 * math.tan(math.radians(session.horizontal_fov / 2)))
    fy = model_height / (2 * math.tan(math.radians(session.vertical_fov / 2)))
    cx, cy = model_width / 2, model_height / 2
    rotations = Rotation.from_quat(
        np.asarray([[f.quaternion.x, f.quaternion.y, f.quaternion.z, f.quaternion.w] for f in session.frames])
    ).as_matrix()
    sift = cv2.SIFT_create(nfeatures=3500, contrastThreshold=0.018)
    features = []
    for index, gray in enumerate(grays):
        reduced = cv2.resize(gray, None, fx=.4, fy=.4, interpolation=cv2.INTER_AREA)
        keypoints, descriptors = sift.detectAndCompute(reduced, None)
        points = np.asarray([keypoint.pt for keypoint in keypoints], np.float32) / .4
        x = (points[:, 0] - cx) / fx
        y = (cy - points[:, 1]) / fy
        rays = np.stack((x, y, -np.ones_like(x)), axis=1)
        rays /= np.linalg.norm(rays, axis=1, keepdims=True)
        features.append((points, descriptors, rays, rays @ rotations[index].T))

    matcher = cv2.BFMatcher(cv2.NORM_L2)
    pairs = []
    centers = -rotations[:, :, 2]
    for first, second in itertools.combinations(range(len(images)), 2):
        angle = math.degrees(math.acos(float(np.clip(centers[first] @ centers[second], -1, 1))))
        if angle > 135 or features[first][1] is None or features[second][1] is None:
            continue
        knn = matcher.knnMatch(features[first][1], features[second][1], k=2)
        good = [(a.queryIdx, a.trainIdx) for a, b in knn if a.distance < .78 * b.distance]
        if len(good) < 8:
            continue
        ids = np.asarray(good, np.int32)
        world_a, world_b = features[first][3], features[second][3]
        angular = np.degrees(np.arccos(np.clip(np.sum(world_a[ids[:, 0]] * world_b[ids[:, 1]], axis=1), -1, 1)))
        ids = ids[angular < 12]
        if len(ids) < 8:
            continue
        homography, mask = cv2.findHomography(features[first][0][ids[:, 0]], features[second][0][ids[:, 1]], cv2.RANSAC, 30)
        if homography is None or mask is None:
            continue
        ids = ids[mask.ravel().astype(bool)]
        residuals = np.degrees(np.arccos(np.clip(np.sum(world_a[ids[:, 0]] * world_b[ids[:, 1]], axis=1), -1, 1)))
        if len(ids) >= 8 and float(np.median(residuals)) <= 9:
            pairs.append((first, second, ids))

    data = [(i, j, features[i][2][a], features[j][2][b]) for i, j, ids in pairs for a, b in ids]
    if not data:
        raise RuntimeError(f"nenhuma correspondência aceita no modo {mode}")
    ia = np.asarray([x[0] for x in data]); ib = np.asarray([x[1] for x in data])
    ra = np.asarray([x[2] for x in data]); rb = np.asarray([x[3] for x in data])

    def objective(values):
        corrected = Rotation.from_rotvec(values[:-1].reshape(len(images), 3)).as_matrix() @ rotations
        scale = values[-1]
        a, b = ra.copy(), rb.copy(); a[:, :2] /= scale; b[:, :2] /= scale
        a /= np.linalg.norm(a, axis=1, keepdims=True); b /= np.linalg.norm(b, axis=1, keepdims=True)
        wa = np.einsum("nij,nj->ni", corrected[ia], a)
        wb = np.einsum("nij,nj->ni", corrected[ib], b)
        residual = ((wa - wb) * 180 / math.pi).reshape(-1)
        return np.concatenate((residual, values[:-1] * 180 / math.pi * .27, [8 * (scale - 1)]))

    initial = np.r_[np.zeros(len(images) * 3), 1.0]
    initial_error = np.linalg.norm(objective(initial)[:len(data) * 3].reshape(-1, 3), axis=1)
    result = least_squares(objective, initial, max_nfev=32, loss="soft_l1", f_scale=1.5, x_scale="jac")
    final_error = np.linalg.norm(objective(result.x)[:len(data) * 3].reshape(-1, 3), axis=1)
    rotations = Rotation.from_rotvec(result.x[:-1].reshape(len(images), 3)).as_matrix() @ rotations
    scale = float(result.x[-1]); fx *= scale; fy *= scale

    yy, xx = np.mgrid[0:height, 0:width].astype(np.float32)
    lon = (xx / width - .5) * 2 * math.pi; lat = (.5 - yy / height) * math.pi
    dx = np.cos(lat) * np.cos(lon); dy = np.cos(lat) * np.sin(lon); dz = np.sin(lat)
    best = np.full((height, width), -1e9, np.float32); result_image = np.zeros((height, width, 3), np.uint8); coverage = np.zeros((height, width), np.uint8)
    for image, rotation in zip(images, rotations):
        x = rotation[0, 0] * dx + rotation[1, 0] * dy + rotation[2, 0] * dz
        y = rotation[0, 1] * dx + rotation[1, 1] * dy + rotation[2, 1] * dz
        z = rotation[0, 2] * dx + rotation[1, 2] * dy + rotation[2, 2] * dz
        inv = np.divide(-1, z, out=np.zeros_like(z), where=z < -.0001)
        u = (cx + fx * x * inv).astype(np.float32); v = (cy - fy * y * inv).astype(np.float32)
        valid = (z < -.1) & (u >= 3) & (u < model_width - 3) & (v >= 3) & (v < model_height - 3)
        margin = np.minimum.reduce([u / model_width, (model_width - u) / model_width, v / model_height, (model_height - v) / model_height])
        score = margin.astype(np.float32); score[~valid] = -1e9
        warped = cv2.remap(image, u, v, cv2.INTER_LINEAR, borderMode=cv2.BORDER_CONSTANT)
        select = score > best; best[select] = score[select]; result_image[select] = warped[select]; coverage[valid] = 255
    cv2.imwrite(str(output / "panorama_max.jpg"), result_image, [cv2.IMWRITE_JPEG_QUALITY, 92])
    cv2.imwrite(str(output / "coverage.png"), coverage)
    report = {"mode": mode, "imageSize": [image_width, image_height], "modelSize": [model_width, model_height], "acceptedPairs": len(pairs), "acceptedCorrespondences": len(data), "initialMedianAngularErrorDegrees": float(np.median(initial_error)), "finalMedianAngularErrorDegrees": float(np.median(final_error)), "focalScale": scale, "coveragePercent": float(np.mean(coverage > 0) * 100)}
    (output / "report.json").write_text(json.dumps(report, indent=2), encoding="utf-8")
    return report


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("session_dir", type=Path)
    parser.add_argument("--output-dir", type=Path, required=True)
    parser.add_argument("--width", type=int, default=2400)
    parser.add_argument("--height", type=int, default=1200)
    args = parser.parse_args()
    session = load_session(args.session_dir)
    reports = {}
    for mode in ("raw-compatible", "corrected"):
        reports[mode] = run_variant(session, mode, args.output_dir / mode, args.width, args.height)
    (args.output_dir / "comparison.json").write_text(json.dumps(reports, indent=2), encoding="utf-8")
    print(json.dumps(reports, indent=2))


if __name__ == "__main__":
    main()
