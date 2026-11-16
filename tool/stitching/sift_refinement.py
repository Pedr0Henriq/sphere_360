"""Optional SIFT/RANSAC pose refinement for the stitching experiment.

This module is intentionally optional: OpenCV and SciPy are dependencies of
the offline experiment only, never of the Flutter plugin.
"""

from __future__ import annotations

import itertools
import json
import math
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import numpy as np

from equirectangular_stitcher import FrameInput, Quaternion, SessionInput


@dataclass(frozen=True)
class SiftResult:
    quaternions: tuple[Quaternion, ...]
    horizontal_fov: float
    vertical_fov: float
    report: dict[str, Any]
    photometric_pairs: tuple[tuple[int, int, np.ndarray, np.ndarray], ...] = ()
    homography_pairs: tuple[tuple[int, int, np.ndarray, float], ...] = ()


def _dependencies():
    try:
        import cv2
        from scipy.optimize import least_squares
        from scipy.spatial.transform import Rotation
    except ImportError as error:
        raise RuntimeError(
            "SIFT refinement requires opencv-python and scipy; "
            "install tool/stitching/requirements-sift.txt"
        ) from error
    return cv2, least_squares, Rotation


def _load_portrait_gray(path: Path) -> np.ndarray:
    from PIL import Image, ImageOps

    with Image.open(path) as source:
        # The current files are portrait after EXIF correction. Applying EXIF
        # here makes the convention explicit and prevents double rotation.
        image = ImageOps.exif_transpose(source).convert("L")
        return np.asarray(image, dtype=np.uint8)


def _quaternion_to_matrix(quaternion: Quaternion, Rotation) -> np.ndarray:
    return Rotation.from_quat(
        [quaternion.x, quaternion.y, quaternion.z, quaternion.w]
    ).as_matrix()


def _matrix_to_quaternion(matrix: np.ndarray, Rotation) -> Quaternion:
    x, y, z, w = Rotation.from_matrix(matrix).as_quat()
    return Quaternion(float(w), float(x), float(y), float(z)).normalized()


def _local_rays(points: np.ndarray, shape: tuple[int, ...], fx: float, fy: float) -> np.ndarray:
    height, width = shape[:2]
    cx, cy = width / 2.0, height / 2.0
    x = (points[:, 0] - cx) / fx
    y = (cy - points[:, 1]) / fy
    rays = np.stack((x, y, -np.ones_like(x)), axis=1)
    return rays / np.linalg.norm(rays, axis=1, keepdims=True)


def refine_with_sift(
    session: SessionInput,
    *,
    scale: float = 0.4,
    max_features: int = 3500,
    contrast_threshold: float = 0.018,
    ratio_threshold: float = 0.78,
    angular_threshold: float = 12.0,
    ransac_threshold: float = 30.0,
    max_nfev: int = 32,
) -> SiftResult:
    cv2, least_squares, Rotation = _dependencies()
    images = [_load_portrait_gray(frame.path) for frame in session.frames]
    height, width = images[0].shape[:2]
    fx = width / (2 * math.tan(math.radians(session.horizontal_fov / 2)))
    fy = height / (2 * math.tan(math.radians(session.vertical_fov / 2)))
    rotations = np.asarray(
        [_quaternion_to_matrix(frame.quaternion, Rotation) for frame in session.frames]
    )

    sift = cv2.SIFT_create(
        nfeatures=max_features, contrastThreshold=contrast_threshold
    )
    features = []
    for image in images:
        reduced = cv2.resize(image, None, fx=scale, fy=scale, interpolation=cv2.INTER_AREA)
        keypoints, descriptors = sift.detectAndCompute(reduced, None)
        points = np.asarray([keypoint.pt for keypoint in keypoints], dtype=np.float32) / scale
        rays = _local_rays(points, image.shape, fx, fy)
        world_rays = rays @ rotations[len(features)].T
        features.append((points, descriptors, rays, world_rays))

    matcher = cv2.BFMatcher(cv2.NORM_L2)
    matches_data: list[tuple[int, int, np.ndarray]] = []
    photometric_pairs: list[tuple[int, int, np.ndarray, np.ndarray]] = []
    homography_pairs: list[tuple[int, int, np.ndarray, float]] = []
    pair_reports: list[dict[str, Any]] = []
    centers = -rotations[:, :, 2]
    for first, second in itertools.combinations(range(len(images)), 2):
        center_angle = math.degrees(
            math.acos(float(np.clip(centers[first] @ centers[second], -1, 1)))
        )
        if center_angle > 135:
            continue
        points_a, descriptors_a, _, world_a = features[first]
        points_b, descriptors_b, _, world_b = features[second]
        if descriptors_a is None or descriptors_b is None:
            continue
        knn = matcher.knnMatch(descriptors_a, descriptors_b, k=2)
        good = [(match.queryIdx, match.trainIdx) for match, other in knn if match.distance < ratio_threshold * other.distance]
        if not good:
            continue
        ids = np.asarray(good, dtype=np.int32)
        angles = np.degrees(
            np.arccos(np.clip(np.sum(world_a[ids[:, 0]] * world_b[ids[:, 1]], axis=1), -1, 1))
        )
        ids = ids[angles < angular_threshold]
        if len(ids) < 8:
            continue
        homography, mask = cv2.findHomography(
            points_a[ids[:, 0]], points_b[ids[:, 1]], cv2.RANSAC, ransac_threshold
        )
        if homography is None or mask is None:
            continue
        ids = ids[mask.ravel().astype(bool)]
        projected = cv2.perspectiveTransform(
            points_a[ids[:, 0]].reshape(-1, 1, 2), homography
        ).reshape(-1, 2)
        pixel_errors = np.linalg.norm(
            projected - points_b[ids[:, 1]], axis=1
        )
        residuals = np.degrees(
            np.arccos(
                np.clip(
                    np.sum(world_a[ids[:, 0]] * world_b[ids[:, 1]], axis=1), -1, 1
                )
            )
        )
        pair_reports.append({
            "firstFrame": first,
            "secondFrame": second,
            "centerAngleDegrees": center_angle,
            "matchesAfterRatio": len(good),
            "ransacInliers": int(len(ids)),
            "medianPixelReprojectionError": float(np.median(pixel_errors)) if len(pixel_errors) else None,
            "p90PixelReprojectionError": float(np.percentile(pixel_errors, 90)) if len(pixel_errors) else None,
            "medianAngularErrorDegrees": float(np.median(residuals)) if len(residuals) else None,
            "homography": homography.tolist(),
        })
        if len(ids) >= 8 and np.median(residuals) <= 9:
            matches_data.append((first, second, ids))
            homography_pairs.append((first, second, homography.copy(), float(np.median(pixel_errors))))
            photometric_pairs.append(
                (first, second, points_a[ids[:, 0]].copy(), points_b[ids[:, 1]].copy())
            )

    data = []
    for first, second, ids in matches_data:
        for point_a, point_b in ids:
            data.append((first, second, features[first][2][point_a], features[second][2][point_b]))
    if not data:
        raise RuntimeError("SIFT não encontrou correspondências geométricas suficientes")

    index_a = np.asarray([item[0] for item in data], dtype=np.int32)
    index_b = np.asarray([item[1] for item in data], dtype=np.int32)
    rays_a = np.asarray([item[2] for item in data], dtype=np.float64)
    rays_b = np.asarray([item[3] for item in data], dtype=np.float64)

    def objective(values: np.ndarray) -> np.ndarray:
        corrected = Rotation.from_rotvec(values[:-1].reshape(len(images), 3)).as_matrix() @ rotations
        focal_scale = values[-1]
        corrected_a = rays_a.copy()
        corrected_b = rays_b.copy()
        corrected_a[:, :2] /= focal_scale
        corrected_b[:, :2] /= focal_scale
        corrected_a /= np.linalg.norm(corrected_a, axis=1, keepdims=True)
        corrected_b /= np.linalg.norm(corrected_b, axis=1, keepdims=True)
        world_a = np.einsum("nij,nj->ni", corrected[index_a], corrected_a)
        world_b = np.einsum("nij,nj->ni", corrected[index_b], corrected_b)
        residual = ((world_a - world_b) * 180 / math.pi).reshape(-1)
        prior = values[:-1] * 180 / math.pi * 0.27
        return np.concatenate((residual, prior, [8 * (focal_scale - 1)]))

    initial = np.r_[np.zeros(len(images) * 3), 1.0]
    initial_errors = np.linalg.norm(objective(initial)[: len(data) * 3].reshape(-1, 3), axis=1)
    result = least_squares(
        objective,
        initial,
        max_nfev=max_nfev,
        loss="soft_l1",
        f_scale=1.5,
        x_scale="jac",
    )
    final_errors = np.linalg.norm(objective(result.x)[: len(data) * 3].reshape(-1, 3), axis=1)
    corrected_rotations = Rotation.from_rotvec(
        result.x[:-1].reshape(len(images), 3)
    ).as_matrix() @ rotations
    focal_scale = float(result.x[-1])
    corrected_fx, corrected_fy = fx * focal_scale, fy * focal_scale
    report = {
        "method": "SIFT + Lowe ratio + angular filter + homography RANSAC + least_squares",
        "imageSizeAfterExif": {"width": width, "height": height},
        "featuresPerFrame": [len(item[0]) for item in features],
        "acceptedPairs": len(matches_data),
        "acceptedCorrespondences": len(data),
        "pairs": pair_reports,
        "initialMedianAngularErrorDegrees": float(np.median(initial_errors)),
        "finalMedianAngularErrorDegrees": float(np.median(final_errors)),
        "focalScale": focal_scale,
        "correctedFocalPixels": {"x": corrected_fx, "y": corrected_fy},
        "warnings": [
            "resultado depende da qualidade dos matches visuais",
            "parallax e distorção óptica não são modelados",
        ],
    }
    corrected_horizontal = math.degrees(2 * math.atan(width / (2 * corrected_fx)))
    corrected_vertical = math.degrees(2 * math.atan(height / (2 * corrected_fy)))
    return SiftResult(
        tuple(_matrix_to_quaternion(matrix, Rotation) for matrix in corrected_rotations),
        corrected_horizontal,
        corrected_vertical,
        report,
        tuple(photometric_pairs),
        tuple(homography_pairs),
    )


def write_sift_report(report: dict[str, Any], output_dir: Path) -> None:
    output_dir.mkdir(parents=True, exist_ok=True)
    (output_dir / "sift_refinement_report.json").write_text(
        json.dumps(report, indent=2, ensure_ascii=False), encoding="utf-8"
    )
