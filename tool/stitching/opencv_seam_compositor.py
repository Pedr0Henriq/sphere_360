"""Optional OpenCV seam compositor for the stitching experiment."""

from __future__ import annotations

import math
from pathlib import Path
from typing import Any

import numpy as np

from equirectangular_stitcher import (
    FrameInput,
    Quaternion,
    SessionInput,
    _equirectangular_vectors,
    _load_oriented_image,
    _rotate_global_to_camera,
)


def compose_with_opencv_seams(
    session: SessionInput,
    *,
    output_size: tuple[int, int],
    refined_quaternions: tuple[Quaternion, ...] | None = None,
    exposure_gains: np.ndarray | None = None,
    multiband: bool = False,
) -> tuple[Any, np.ndarray, np.ndarray, dict[str, Any]]:
    try:
        import cv2
        from PIL import Image
    except ImportError as error:
        raise RuntimeError("cv-seam requires opencv-python and pillow") from error

    width, height = output_size
    vectors = _equirectangular_vectors(width, height)
    half_h = math.tan(math.radians(session.horizontal_fov / 2))
    half_v = math.tan(math.radians(session.vertical_fov / 2))
    images: list[np.ndarray] = []
    masks: list[np.ndarray] = []
    warnings = list(session.warnings)
    processed = 0

    for index, frame in enumerate(session.frames):
        if not frame.path.exists():
            warnings.append(f"imagem ausente: {frame.path}")
            continue
        image = _load_oriented_image(frame.path)
        quaternion = refined_quaternions[index] if refined_quaternions else frame.quaternion
        local = _rotate_global_to_camera(vectors, quaternion)
        front = local[:, 2] < -1e-6
        safe_z = np.where(front, -local[:, 2], 1.0)
        normalized_x = (local[:, 0] / safe_z) / half_h
        normalized_y = -(local[:, 1] / safe_z) / half_v
        valid = (
            front
            & (normalized_x >= -1)
            & (normalized_x <= 1)
            & (normalized_y >= -1)
            & (normalized_y <= 1)
        )
        image_height, image_width = image.shape[:2]
        map_x = ((normalized_x + 1) * 0.5 * (image_width - 1)).reshape(height, width).astype(np.float32)
        map_y = ((normalized_y + 1) * 0.5 * (image_height - 1)).reshape(height, width).astype(np.float32)
        source = np.clip(image * 255, 0, 255).astype(np.uint8)
        warped = cv2.remap(
            cv2.cvtColor(source, cv2.COLOR_RGB2BGR),
            map_x,
            map_y,
            cv2.INTER_LINEAR,
            borderMode=cv2.BORDER_CONSTANT,
        )
        if exposure_gains is not None:
            gain = exposure_gains[index][None, None, ::-1]
            warped = np.clip(warped.astype(np.float32) * gain, 0, 255).astype(np.uint8)
        mask = (valid.reshape(height, width).astype(np.uint8) * 255)
        images.append(warped)
        masks.append(mask)
        processed += 1

    if not images:
        raise RuntimeError("nenhuma imagem válida para composição cv-seam")
    try:
        seam_finder = cv2.detail_DpSeamFinder("COLOR_GRAD")
        seam_finder.find(images, [(0, 0)] * len(images), masks)
    except Exception as error:
        warnings.append(f"DpSeamFinder falhou; usando máscaras originais: {error}")

    if multiband:
        blender = cv2.detail_MultiBandBlender()
        blender.setNumBands(4)
        blender.prepare((0, 0, width, height))
        for image, mask in zip(images, masks):
            blender.feed(image.astype(np.int16), mask, (0, 0))
        result, result_mask = blender.blend(None, None)
        output = np.clip(result, 0, 255).astype(np.uint8)
        valid_output = result_mask[..., 0] > 0
        coverage = np.zeros((height, width), dtype=np.uint16)
        for mask in masks:
            coverage += (mask > 0).astype(np.uint16)
        output_image = Image.fromarray(cv2.cvtColor(output, cv2.COLOR_BGR2RGB), mode="RGB")
        report = {
            "photographsProcessed": processed,
            "orientationsProvided": len(session.frames),
            "fovHorizontal": session.horizontal_fov,
            "fovVertical": session.vertical_fov,
            "panoramaWidth": width,
            "panoramaHeight": height,
            "projectedPixelPercent": float(np.count_nonzero(valid_output) * 100 / valid_output.size),
            "unfilledPixelPercent": float(np.count_nonzero(~valid_output) * 100 / valid_output.size),
            "maximumContributionsPerPixel": int(coverage.max(initial=0)),
            "blendMode": "cv-multiband",
            "seamFinder": "DpSeamFinder COLOR_GRAD + MultiBandBlender",
            "warnings": warnings,
        }
        return output_image, coverage, valid_output, report

    accumulator = np.zeros((height, width, 3), dtype=np.float64)
    weight_sum = np.zeros((height, width), dtype=np.float64)
    coverage = np.zeros((height, width), dtype=np.uint16)
    for image, mask in zip(images, masks):
        weight = cv2.distanceTransform(mask, cv2.DIST_L2, 3).astype(np.float64)
        weight[mask > 0] = np.maximum(weight[mask > 0], 1.0)
        accumulator += image.astype(np.float64) * weight[:, :, None]
        weight_sum += weight
        coverage += (mask > 0).astype(np.uint16)
    valid_output = weight_sum > 0
    output = np.zeros_like(accumulator, dtype=np.uint8)
    output[valid_output] = np.clip(
        accumulator[valid_output] / weight_sum[valid_output, None], 0, 255
    ).astype(np.uint8)
    output_image = Image.fromarray(cv2.cvtColor(output, cv2.COLOR_BGR2RGB), mode="RGB")
    report = {
        "photographsProcessed": processed,
        "orientationsProvided": len(session.frames),
        "fovHorizontal": session.horizontal_fov,
        "fovVertical": session.vertical_fov,
        "panoramaWidth": width,
        "panoramaHeight": height,
        "projectedPixelPercent": float(np.count_nonzero(valid_output) * 100 / valid_output.size),
        "unfilledPixelPercent": float(np.count_nonzero(~valid_output) * 100 / valid_output.size),
        "maximumContributionsPerPixel": int(coverage.max(initial=0)),
        "blendMode": "cv-seam",
        "seamFinder": "DpSeamFinder COLOR_GRAD",
        "warnings": warnings,
    }
    return output_image, coverage, valid_output, report
