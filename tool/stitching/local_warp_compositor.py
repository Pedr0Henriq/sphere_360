"""Conservative local-homography contribution for the stitching experiment."""

from __future__ import annotations

import math
from pathlib import Path
from typing import Any

import numpy as np

from equirectangular_stitcher import (
    SessionInput,
    _bilinear_sample,
    _equirectangular_vectors,
    _load_oriented_image,
    _project_frame,
    _rotate_global_to_camera,
)


def compose_with_local_warps(
    session: SessionInput,
    homography_pairs: tuple[tuple[int, int, np.ndarray, float], ...],
    *,
    output_size: tuple[int, int] = (2048, 1024),
    refined_quaternions=None,
    exposure_gains=None,
    max_pair_error: float = 8.0,
) -> tuple[Any, np.ndarray, np.ndarray, dict[str, Any]]:
    from PIL import Image

    width, height = output_size
    vectors = _equirectangular_vectors(width, height)
    accum = np.zeros((vectors.shape[0], 3), dtype=np.float64)
    weights = np.zeros(vectors.shape[0], dtype=np.float64)
    coverage = np.zeros(vectors.shape[0], dtype=np.uint16)
    images = [_load_oriented_image(frame.path) for frame in session.frames]
    quaternions = refined_quaternions or tuple(frame.quaternion for frame in session.frames)

    for index, frame in enumerate(session.frames):
        pixels, indices, source_weights = _project_frame(
            frame, vectors, session.horizontal_fov, session.vertical_fov, quaternions[index], images[index]
        )
        if exposure_gains is not None:
            pixels = np.clip(pixels * exposure_gains[index][None, :], 0, 1)
        accum[indices] += pixels * source_weights[:, None]
        weights[indices] += source_weights
        coverage[indices] += 1

    accepted = 0
    for first, second, homography, error in homography_pairs:
        if error > max_pair_error:
            continue
        inverse = np.linalg.inv(homography)
        local = _rotate_global_to_camera(vectors, quaternions[first])
        front = local[:, 2] < -1e-6
        safe_z = np.where(front, -local[:, 2], 1.0)
        p1x = (local[:, 0] / safe_z) / math.tan(math.radians(session.horizontal_fov / 2))
        p1y = -(local[:, 1] / safe_z) / math.tan(math.radians(session.vertical_fov / 2))
        first_image = images[first]
        second_image = images[second]
        p1 = np.stack(((p1x + 1) * 0.5 * (first_image.shape[1] - 1),
                       (p1y + 1) * 0.5 * (first_image.shape[0] - 1),
                       np.ones_like(p1x)), axis=1)
        p2 = p1 @ inverse.T
        p2 /= np.maximum(np.abs(p2[:, 2:3]), 1e-12)
        valid = (
            front & (p1[:, 0] >= 0) & (p1[:, 0] < first_image.shape[1])
            & (p1[:, 1] >= 0) & (p1[:, 1] < first_image.shape[0])
            & (p2[:, 0] >= 0) & (p2[:, 0] < second_image.shape[1] - 1)
            & (p2[:, 1] >= 0) & (p2[:, 1] < second_image.shape[0] - 1)
        )
        indices = np.flatnonzero(valid)
        if not len(indices):
            continue
        warped = _bilinear_sample(second_image, p2[indices, 0], p2[indices, 1])
        center = np.clip(1 - np.maximum(np.abs(p1x[indices]), np.abs(p1y[indices])), 0.05, 1.0)
        local_weight = center * 0.35
        if exposure_gains is not None:
            warped = np.clip(warped * exposure_gains[second][None, :], 0, 1)
        accum[indices] += warped * local_weight[:, None]
        weights[indices] += local_weight
        coverage[indices] += 1
        accepted += 1

    valid_output = weights > 0
    output = np.zeros_like(accum)
    output[valid_output] = accum[valid_output] / weights[valid_output, None]
    image = Image.fromarray(np.clip(output.reshape(height, width, 3) * 255, 0, 255).astype(np.uint8), "RGB")
    report = {
        "blendMode": "local-warp",
        "localWarpPairsUsed": accepted,
        "localWarpMaximumErrorPixels": max_pair_error,
        "projectedPixelPercent": float(np.count_nonzero(valid_output) * 100 / valid_output.size),
        "unfilledPixelPercent": float(np.count_nonzero(~valid_output) * 100 / valid_output.size),
        "maximumContributionsPerPixel": int(coverage.max(initial=0)),
        "warnings": ["local homographies are experimental and planar; parallax remains"],
    }
    return image, coverage, valid_output.reshape(height, width), report
