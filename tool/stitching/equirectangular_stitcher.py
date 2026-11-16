"""Quaternion-guided equirectangular reprojection proof of concept.

The convention matches SphereTargetProjection:
  * global direction is (x=sin(heading)cos(elevation),
    y=cos(heading)cos(elevation), z=sin(elevation));
  * a recorded quaternion maps camera-local vectors to the global frame;
  * the rear camera optical axis is local -Z.

This module deliberately does not perform full feature matching, exposure
compensation, or distortion correction. It can, however, perform a small,
deterministic pose refinement against the overlap of the photographs.
"""

from __future__ import annotations

import json
import math
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Iterable

import numpy as np
from PIL import Image, ImageDraw, ImageOps


@dataclass(frozen=True)
class Quaternion:
    w: float
    x: float
    y: float
    z: float

    def normalized(self) -> "Quaternion":
        norm = math.sqrt(self.w * self.w + self.x * self.x + self.y * self.y + self.z * self.z)
        if norm < 1e-12:
            raise ValueError("quaterniono inválido: norma zero")
        return Quaternion(self.w / norm, self.x / norm, self.y / norm, self.z / norm)


@dataclass(frozen=True)
class FrameInput:
    path: Path
    quaternion: Quaternion
    target_id: str | None = None
    captured_at: str | None = None
    camera_id: str | None = None
    orientation_timestamp_nanos: int | None = None


@dataclass(frozen=True)
class SessionInput:
    session_id: str
    frames: tuple[FrameInput, ...]
    horizontal_fov: float
    vertical_fov: float
    warnings: tuple[str, ...] = ()


def _multiply_quaternions(first: Quaternion, second: Quaternion) -> Quaternion:
    return Quaternion(
        first.w * second.w - first.x * second.x - first.y * second.y - first.z * second.z,
        first.w * second.x + first.x * second.w + first.y * second.z - first.z * second.y,
        first.w * second.y - first.x * second.z + first.y * second.w + first.z * second.x,
        first.w * second.z + first.x * second.y - first.y * second.x + first.z * second.w,
    ).normalized()


def _axis_angle(axis: np.ndarray, degrees: float) -> Quaternion:
    unit = axis / np.linalg.norm(axis)
    half = math.radians(degrees) / 2
    sine = math.sin(half)
    return Quaternion(math.cos(half), *(unit * sine))


def _refined_quaternion(
    quaternion: Quaternion,
    yaw: float,
    pitch: float,
    roll: float,
) -> Quaternion:
    optical_axis = camera_optical_axis_global(quaternion)
    delta = _multiply_quaternions(
        _axis_angle(np.array([0.0, 0.0, 1.0]), yaw),
        _multiply_quaternions(
            _axis_angle(np.array([1.0, 0.0, 0.0]), pitch),
            _axis_angle(optical_axis, roll),
        ),
    )
    return _multiply_quaternions(delta, quaternion)


def load_session(
    session_dir: Path,
    *,
    horizontal_fov: float | None = None,
    vertical_fov: float | None = None,
) -> SessionInput:
    """Loads a persisted Dart session without inventing orientations."""

    manifest_path = session_dir / "session.json"
    if not manifest_path.exists():
        raise FileNotFoundError(f"manifesto ausente: {manifest_path}")
    data = json.loads(manifest_path.read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        raise ValueError("session.json não contém um objeto JSON")

    warnings: list[str] = []
    session_h = data.get("horizontalFov")
    session_v = data.get("verticalFov")
    resolved_h = horizontal_fov if horizontal_fov is not None else session_h
    resolved_v = vertical_fov if vertical_fov is not None else session_v
    if resolved_h is None or resolved_v is None:
        raise ValueError(
            "FOV da sessão ausente; forneça --fov-horizontal e --fov-vertical"
        )
    if horizontal_fov is not None or vertical_fov is not None:
        warnings.append("FOV fornecido pela linha de comando, não pelo manifesto")

    raw_frames = data.get("frames")
    if not isinstance(raw_frames, list):
        raise ValueError("session.json não contém uma lista frames")

    frames: list[FrameInput] = []
    for index, raw in enumerate(raw_frames):
        if not isinstance(raw, dict):
            warnings.append(f"frame {index}: registro inválido")
            continue
        raw_orientation = raw.get("orientation")
        if not isinstance(raw_orientation, dict):
            warnings.append(f"frame {index}: quaternion ausente")
            continue
        try:
            quaternion = Quaternion(
                float(raw_orientation["w"]),
                float(raw_orientation["x"]),
                float(raw_orientation["y"]),
                float(raw_orientation["z"]),
            ).normalized()
        except (KeyError, TypeError, ValueError) as error:
            warnings.append(f"frame {index}: quaternion inválido ({error})")
            continue

        raw_path = raw.get("path")
        if not isinstance(raw_path, str):
            warnings.append(f"frame {index}: caminho ausente")
            continue
        path = Path(raw_path)
        local_path = session_dir / path.name
        if path.is_absolute():
            if not path.exists() and local_path.exists():
                warnings.append(
                    f"frame {index}: caminho Android remapeado para {local_path}"
                )
                path = local_path
        else:
            path = session_dir / path
        frames.append(
            FrameInput(
                path=path,
                quaternion=quaternion,
                target_id=raw.get("targetId"),
                captured_at=raw.get("capturedAt"),
                camera_id=raw.get("cameraId") or data.get("cameraId"),
                orientation_timestamp_nanos=raw_orientation.get("timestampNanos"),
            )
        )

    if len(frames) != len(raw_frames):
        warnings.append("alguns frames foram ignorados por falta de quaternion válido")
    if not frames:
        raise ValueError("nenhum frame com quaternion utilizável")

    return SessionInput(
        session_id=str(data.get("id") or session_dir.name),
        frames=tuple(frames),
        horizontal_fov=float(resolved_h),
        vertical_fov=float(resolved_v),
        warnings=tuple(warnings),
    )


def _rotate_global_to_camera(vectors: np.ndarray, quaternion: Quaternion) -> np.ndarray:
    """Applies q^-1 * vector * q to an array of global vectors."""

    q = quaternion.normalized()
    # Inverse quaternion has a negated vector part. The optimized cross-product
    # form is equivalent to rotating each vector by q inverse.
    qv = np.array([-q.x, -q.y, -q.z], dtype=np.float64)
    qw = q.w
    t = 2.0 * np.cross(qv, vectors)
    return vectors + qw * t + np.cross(qv, t)


def camera_optical_axis_global(quaternion: Quaternion) -> np.ndarray:
    """Returns the global direction of the rear camera optical axis."""

    q = quaternion.normalized()
    vector = np.array([[0.0, 0.0, -1.0]], dtype=np.float64)
    qv = np.array([q.x, q.y, q.z], dtype=np.float64)
    t = 2.0 * np.cross(qv, vector)
    return (vector + q.w * t + np.cross(qv, t))[0]


def _bilinear_sample(image: np.ndarray, source_x: np.ndarray, source_y: np.ndarray) -> np.ndarray:
    height, width = image.shape[:2]
    x0 = np.floor(source_x).astype(np.int32)
    y0 = np.floor(source_y).astype(np.int32)
    x1 = np.minimum(x0 + 1, width - 1)
    y1 = np.minimum(y0 + 1, height - 1)
    wx = (source_x - x0)[..., None]
    wy = (source_y - y0)[..., None]
    top = image[y0, x0] * (1 - wx) + image[y0, x1] * wx
    bottom = image[y1, x0] * (1 - wx) + image[y1, x1] * wx
    return top * (1 - wy) + bottom * wy


def _load_oriented_image(path: Path) -> np.ndarray:
    with Image.open(path) as source:
        # This applies EXIF orientation once and removes the orientation tag
        # from the in-memory representation used by the projection.
        oriented = ImageOps.exif_transpose(source).convert("RGB")
        return np.asarray(oriented, dtype=np.float32) / 255.0


def _equirectangular_vectors(width: int, height: int) -> np.ndarray:
    px = (np.arange(width, dtype=np.float64) + 0.5) / width
    py = (np.arange(height, dtype=np.float64) + 0.5) / height
    heading = (px - 0.5) * 2 * math.pi
    elevation = (0.5 - py) * math.pi
    heading_grid, elevation_grid = np.meshgrid(heading, elevation)
    cos_elevation = np.cos(elevation_grid)
    return np.stack(
        (
            cos_elevation * np.sin(heading_grid),
            cos_elevation * np.cos(heading_grid),
            np.sin(elevation_grid),
        ),
        axis=-1,
    ).reshape(-1, 3)


def _project_frame(
    frame: FrameInput,
    vectors: np.ndarray,
    horizontal_fov: float,
    vertical_fov: float,
    quaternion: Quaternion | None = None,
    image: np.ndarray | None = None,
) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    """Projects one frame and returns RGB pixels, valid indices and weights."""
    image = image if image is not None else _load_oriented_image(frame.path)
    local = _rotate_global_to_camera(vectors, quaternion or frame.quaternion)
    front = local[:, 2] < -1e-6
    half_h = math.radians(horizontal_fov / 2)
    half_v = math.radians(vertical_fov / 2)
    safe_z = np.where(front, -local[:, 2], 1.0)
    normalized_x = (local[:, 0] / safe_z) / math.tan(half_h)
    normalized_y = -(local[:, 1] / safe_z) / math.tan(half_v)
    valid = (
        front
        & (normalized_x >= -1)
        & (normalized_x <= 1)
        & (normalized_y >= -1)
        & (normalized_y <= 1)
    )
    indices = np.flatnonzero(valid)
    if not len(indices):
        return np.empty((0, 3)), indices, np.empty(0)
    image_height, image_width = image.shape[:2]
    source_x = (normalized_x[valid] + 1) * 0.5 * (image_width - 1)
    source_y = (normalized_y[valid] + 1) * 0.5 * (image_height - 1)
    pixels = _bilinear_sample(image, source_x, source_y)
    weights = np.clip(
        1.0 - np.maximum(np.abs(normalized_x[valid]), np.abs(normalized_y[valid])),
        0.05,
        1.0,
    )
    return pixels, indices, weights


def _render_frame(
    frame: FrameInput,
    vectors: np.ndarray,
    horizontal_fov: float,
    vertical_fov: float,
    quaternion: Quaternion | None = None,
    image: np.ndarray | None = None,
) -> tuple[np.ndarray, np.ndarray, np.ndarray]:
    pixels, indices, weights = _project_frame(
        frame, vectors, horizontal_fov, vertical_fov, quaternion, image
    )
    rendered = np.zeros((vectors.shape[0], 3), dtype=np.float64)
    rendered_weights = np.zeros(vectors.shape[0], dtype=np.float64)
    rendered[indices] = pixels
    rendered_weights[indices] = weights
    return rendered, rendered_weights, indices


def _overlap_score(candidate: np.ndarray, candidate_weights: np.ndarray,
                   reference: np.ndarray, reference_weights: np.ndarray) -> float:
    valid = (candidate_weights > 0) & (reference_weights > 0)
    if np.count_nonzero(valid) < 128:
        return -1.0
    candidate_luma = candidate[valid] @ np.array([0.2126, 0.7152, 0.0722])
    reference_luma = reference[valid] @ np.array([0.2126, 0.7152, 0.0722])
    candidate_luma -= candidate_luma.mean()
    reference_luma -= reference_luma.mean()
    denominator = np.linalg.norm(candidate_luma) * np.linalg.norm(reference_luma)
    if denominator < 1e-8:
        return -1.0
    return float(np.dot(candidate_luma, reference_luma) / denominator)


def refine_frame_orientations(
    session: SessionInput,
    *,
    output_size: tuple[int, int] = (256, 128),
    passes: int = 1,
    search_degrees: tuple[float, ...] = (-4.0, -2.0, 0.0, 2.0, 4.0),
) -> tuple[tuple[Quaternion, ...], list[dict[str, float]]]:
    """Refines poses using low-resolution normalized correlation.

    The quaternion remains the initial pose. This is deliberately a local
    search, not a global optimizer: it helps compensate small capture and FOV
    errors, but cannot correct parallax or a wrong camera reference frame.
    """
    width, height = output_size
    vectors = _equirectangular_vectors(width, height)
    poses = [frame.quaternion for frame in session.frames]
    images = {
        index: _load_oriented_image(frame.path)
        for index, frame in enumerate(session.frames)
        if frame.path.exists()
    }
    diagnostics: list[dict[str, float]] = []
    for _ in range(max(1, passes)):
        for index, frame in enumerate(session.frames):
            reference = np.zeros((vectors.shape[0], 3), dtype=np.float64)
            reference_weights = np.zeros(vectors.shape[0], dtype=np.float64)
            for other_index, other in enumerate(session.frames):
                if other_index == index or not other.path.exists():
                    continue
                pixels, weights, _ = _render_frame(
                    other,
                    vectors,
                    session.horizontal_fov,
                    session.vertical_fov,
                    poses[other_index],
                    images.get(other_index),
                )
                reference += pixels * weights[:, None]
                reference_weights += weights
            valid_reference = reference_weights > 0
            reference[valid_reference] /= reference_weights[valid_reference, None]

            best_pose = poses[index]
            baseline, baseline_weights, _ = _render_frame(
                frame,
                vectors,
                session.horizontal_fov,
                session.vertical_fov,
                poses[index],
                images.get(index),
            )
            best_score = _overlap_score(
                baseline, baseline_weights, reference, reference_weights
            )
            baseline_score = best_score
            best_delta = (0.0, 0.0, 0.0)
            for yaw in search_degrees:
                for pitch in search_degrees:
                    for roll in (-2.0, 0.0, 2.0):
                        candidate_pose = _refined_quaternion(frame.quaternion, yaw, pitch, roll)
                        candidate, candidate_weights, _ = _render_frame(
                            frame,
                            vectors,
                            session.horizontal_fov,
                            session.vertical_fov,
                            candidate_pose,
                            images.get(index),
                        )
                        score = _overlap_score(
                            candidate, candidate_weights, reference, reference_weights
                        )
                        if score > best_score + 1e-4:
                            best_score = score
                            best_pose = candidate_pose
                            best_delta = (yaw, pitch, roll)
            poses[index] = best_pose
            diagnostics.append({
                "frame": float(index),
                "yawDegrees": best_delta[0],
                "pitchDegrees": best_delta[1],
                "rollDegrees": best_delta[2],
                "score": best_score,
                "baselineScore": baseline_score,
                "accepted": bool(best_delta != (0.0, 0.0, 0.0)),
            })
    return tuple(poses), diagnostics


def _gray_thumbnail(image: np.ndarray, width: int = 320) -> np.ndarray:
    height, source_width = image.shape[:2]
    target_height = max(16, round(height * width / source_width))
    thumbnail = Image.fromarray(np.clip(image * 255, 0, 255).astype(np.uint8))
    thumbnail = thumbnail.resize((width, target_height), Image.Resampling.BILINEAR)
    rgb = np.asarray(thumbnail, dtype=np.float32) / 255.0
    return rgb @ np.array([0.2126, 0.7152, 0.0722], dtype=np.float32)


def _image_descriptors(
    image: np.ndarray,
    *,
    max_points: int = 300,
    patch_radius: int = 5,
) -> tuple[np.ndarray, np.ndarray]:
    """Returns thumbnail coordinates and normalized local patches."""
    gray = _gray_thumbnail(image)
    gy, gx = np.gradient(gray)
    strength = np.hypot(gx, gy)
    border = patch_radius + 2
    strength[:border] = 0
    strength[-border:] = 0
    strength[:, :border] = 0
    strength[:, -border:] = 0

    # Small deterministic non-maximum suppression without external packages.
    candidates = np.argsort(strength.reshape(-1))[::-1]
    points: list[tuple[int, int]] = []
    minimum_distance = 8
    for flat_index in candidates:
        y, x = np.unravel_index(flat_index, strength.shape)
        if strength[y, x] <= 0:
            break
        if all((x - px) ** 2 + (y - py) ** 2 >= minimum_distance**2 for py, px in points):
            points.append((y, x))
            if len(points) >= max_points:
                break
    if not points:
        return np.empty((0, 2), dtype=np.float32), np.empty((0, 0), dtype=np.float32)

    descriptors = []
    valid_points = []
    for y, x in points:
        patch = gray[
            y - patch_radius : y + patch_radius + 1,
            x - patch_radius : x + patch_radius + 1,
        ].astype(np.float32)
        patch -= patch.mean()
        norm = np.linalg.norm(patch)
        if norm < 1e-5:
            continue
        valid_points.append((x, y))
        descriptors.append((patch / norm).reshape(-1))
    return np.asarray(valid_points, dtype=np.float32), np.asarray(descriptors, dtype=np.float32)


def _match_descriptors(
    first_points: np.ndarray,
    first_descriptors: np.ndarray,
    second_points: np.ndarray,
    second_descriptors: np.ndarray,
) -> list[tuple[int, int]]:
    if not len(first_descriptors) or not len(second_descriptors):
        return []
    similarities = first_descriptors @ second_descriptors.T
    matches: list[tuple[int, int]] = []
    for first_index in range(similarities.shape[0]):
        order = np.argsort(similarities[first_index])[::-1]
        best = int(order[0])
        second = float(similarities[first_index, order[1]]) if len(order) > 1 else -1.0
        if float(similarities[first_index, best]) >= 0.72 and float(similarities[first_index, best]) - second >= 0.06:
            matches.append((first_index, best))
    # Enforce a one-to-one relationship and keep the strongest match first.
    matches.sort(key=lambda pair: float(similarities[pair[0], pair[1]]), reverse=True)
    used_second: set[int] = set()
    unique: list[tuple[int, int]] = []
    for first_index, second_index in matches:
        if second_index in used_second:
            continue
        used_second.add(second_index)
        unique.append((first_index, second_index))
    return unique


def _local_rays(
    points: np.ndarray,
    image_shape: tuple[int, ...],
    horizontal_fov: float,
    vertical_fov: float,
) -> np.ndarray:
    height, width = image_shape[:2]
    x = (points[:, 0] / max(1, width - 1) * 2 - 1) * math.tan(math.radians(horizontal_fov / 2))
    y = (points[:, 1] / max(1, height - 1) * 2 - 1) * math.tan(math.radians(vertical_fov / 2))
    rays = np.stack((x, -y, -np.ones_like(x)), axis=1)
    return rays / np.linalg.norm(rays, axis=1, keepdims=True)


def _rotate_vectors(vectors: np.ndarray, quaternion: Quaternion) -> np.ndarray:
    q = quaternion.normalized()
    qv = np.array([q.x, q.y, q.z], dtype=np.float64)
    t = 2.0 * np.cross(qv, vectors)
    return vectors + q.w * t + np.cross(qv, t)


def refine_orientations_from_visual_matches(
    session: SessionInput,
    *,
    passes: int = 1,
    max_points: int = 300,
) -> tuple[tuple[Quaternion, ...], list[dict[str, Any]]]:
    """Uses image correspondences to refine the quaternion-guided poses.

    This is a lightweight proof of concept. It only searches small rotations
    and is intentionally conservative when there are too few reliable matches.
    """
    images = {
        index: _load_oriented_image(frame.path)
        for index, frame in enumerate(session.frames)
        if frame.path.exists()
    }
    features = {
        index: _image_descriptors(image, max_points=max_points)
        for index, image in images.items()
    }
    poses = [frame.quaternion for frame in session.frames]
    pair_matches: dict[tuple[int, int], list[tuple[int, int]]] = {}
    for first in range(len(session.frames)):
        if first not in features:
            continue
        for second in range(first + 1, len(session.frames)):
            if second not in features:
                continue
            axis_first = camera_optical_axis_global(poses[first])
            axis_second = camera_optical_axis_global(poses[second])
            angle = math.degrees(math.acos(float(np.clip(np.dot(axis_first, axis_second), -1, 1))))
            if angle > max(session.horizontal_fov, session.vertical_fov) * 1.1:
                continue
            matches = _match_descriptors(*features[first], *features[second])
            if matches:
                first_points, second_points = features[first][0], features[second][0]
                first_rays = _rotate_vectors(
                    _local_rays(
                        first_points[[match[0] for match in matches]],
                        images[first].shape,
                        session.horizontal_fov,
                        session.vertical_fov,
                    ),
                    poses[first],
                )
                second_rays = _rotate_vectors(
                    _local_rays(
                        second_points[[match[1] for match in matches]],
                        images[second].shape,
                        session.horizontal_fov,
                        session.vertical_fov,
                    ),
                    poses[second],
                )
                angular_errors = np.degrees(
                    np.arccos(np.clip(np.sum(first_rays * second_rays, axis=1), -1, 1))
                )
                matches = [
                    match
                    for match, error in zip(matches, angular_errors)
                    if error <= 12.0
                ]
            if len(matches) >= 4:
                pair_matches[(first, second)] = matches

    diagnostics: list[dict[str, Any]] = []
    for _ in range(max(1, passes)):
        for index, frame in enumerate(session.frames):
            if index not in images:
                continue
            related: list[tuple[np.ndarray, np.ndarray]] = []
            for (first, second), matches in pair_matches.items():
                if index not in (first, second):
                    continue
                first_points, second_points = features[first][0], features[second][0]
                if index == first:
                    candidate_points = first_points[[match[0] for match in matches]]
                    other_points = second_points[[match[1] for match in matches]]
                    other_rays = _rotate_vectors(
                        _local_rays(other_points, images[second].shape, session.horizontal_fov, session.vertical_fov),
                        poses[second],
                    )
                else:
                    candidate_points = second_points[[match[1] for match in matches]]
                    other_points = first_points[[match[0] for match in matches]]
                    other_rays = _rotate_vectors(
                        _local_rays(other_points, images[first].shape, session.horizontal_fov, session.vertical_fov),
                        poses[first],
                    )
                candidate_rays = _local_rays(
                    candidate_points, images[index].shape, session.horizontal_fov, session.vertical_fov
                )
                related.append((candidate_rays, other_rays))
            if not related:
                diagnostics.append({"frame": index, "matches": 0, "accepted": False})
                continue

            def score(pose: Quaternion) -> float:
                errors = []
                for local_rays, other_rays in related:
                    global_rays = _rotate_vectors(local_rays, pose)
                    cosine = np.sum(global_rays * other_rays, axis=1)
                    errors.extend(np.degrees(np.arccos(np.clip(cosine, -1, 1))).tolist())
                errors_array = np.asarray(errors)
                return float(np.mean(np.exp(-0.5 * (errors_array / 3.0) ** 2)))

            baseline_score = score(poses[index])
            best_score = baseline_score
            best_pose = poses[index]
            best_delta = (0.0, 0.0, 0.0)
            for yaw in (-4.0, -2.0, 0.0, 2.0, 4.0):
                for pitch in (-4.0, -2.0, 0.0, 2.0, 4.0):
                    for roll in (-2.0, 0.0, 2.0):
                        candidate = _refined_quaternion(frame.quaternion, yaw, pitch, roll)
                        candidate_score = score(candidate)
                        if candidate_score > best_score + 1e-5:
                            best_score = candidate_score
                            best_pose = candidate
                            best_delta = (yaw, pitch, roll)
            poses[index] = best_pose
            diagnostics.append({
                "frame": index,
                "matches": sum(len(matches) for pair, matches in pair_matches.items() if index in pair),
                "baselineScore": baseline_score,
                "score": best_score,
                "yawDegrees": best_delta[0],
                "pitchDegrees": best_delta[1],
                "rollDegrees": best_delta[2],
                "accepted": best_delta != (0.0, 0.0, 0.0),
            })
    return tuple(poses), diagnostics


def estimate_exposure_gains(
    session: SessionInput,
    *,
    sample_size: tuple[int, int] = (256, 128),
    correspondence_pairs: tuple[tuple[int, int, np.ndarray, np.ndarray], ...] = (),
) -> tuple[np.ndarray, dict[str, Any]]:
    """Estimates per-frame RGB gains from projected overlaps.

    The solve is intentionally conservative: pairwise median log-ratios are
    solved on the overlap graph and gains are clamped to avoid amplifying
    noise or clipping caused by a badly exposed frame.
    """
    width, height = sample_size
    vectors = _equirectangular_vectors(width, height)
    rendered: list[np.ndarray | None] = []
    masks: list[np.ndarray] = []
    for frame in session.frames:
        if not frame.path.exists():
            rendered.append(None)
            masks.append(np.zeros(vectors.shape[0], dtype=bool))
            continue
        pixels, indices, _ = _project_frame(
            frame, vectors, session.horizontal_fov, session.vertical_fov
        )
        image = np.zeros((vectors.shape[0], 3), dtype=np.float32)
        image[indices] = pixels
        mask = np.zeros(vectors.shape[0], dtype=bool)
        mask[indices] = True
        rendered.append(image)
        masks.append(mask)

    equations: list[tuple[int, int, np.ndarray, float]] = []
    if correspondence_pairs:
        images = [_load_oriented_image(frame.path) for frame in session.frames]
        for first, second, first_points, second_points in correspondence_pairs:
            if len(first_points) == 0:
                continue
            first_samples = []
            second_samples = []
            for first_point, second_point in zip(first_points, second_points):
                fx, fy = np.round(first_point).astype(int)
                sx, sy = np.round(second_point).astype(int)
                if (
                    2 <= fx < images[first].shape[1] - 2
                    and 2 <= fy < images[first].shape[0] - 2
                    and 2 <= sx < images[second].shape[1] - 2
                    and 2 <= sy < images[second].shape[0] - 2
                ):
                    first_samples.append(images[first][fy, fx])
                    second_samples.append(images[second][sy, sx])
            if len(first_samples) < 8:
                continue
            first_pixels = np.clip(np.asarray(first_samples), 1 / 255, 1)
            second_pixels = np.clip(np.asarray(second_samples), 1 / 255, 1)
            log_ratio = np.log(second_pixels) - np.log(first_pixels)
            robust_ratio = np.median(log_ratio, axis=0)
            if float(np.linalg.norm(robust_ratio)) <= 0.45:
                equations.append((first, second, robust_ratio, float(len(first_samples))))

    used_correspondences = bool(correspondence_pairs)
    if equations and used_correspondences:
        # Correspondence-guided equations are sufficient; do not dilute them
        # with all geometric overlap pixels.
        pass
    elif used_correspondences:
        equations = []

    if not used_correspondences:
      for first in range(len(session.frames)):
        if rendered[first] is None:
            continue
        for second in range(first + 1, len(session.frames)):
            if rendered[second] is None:
                continue
            overlap = masks[first] & masks[second]
            if np.count_nonzero(overlap) < 32:
                continue
            first_pixels = np.clip(rendered[first][overlap], 1 / 255, 1)
            second_pixels = np.clip(rendered[second][overlap], 1 / 255, 1)
            log_ratio = np.log(second_pixels) - np.log(first_pixels)
            robust_ratio = np.median(log_ratio, axis=0)
            # Ignore pair relations dominated by severe exposure/content change.
            if float(np.linalg.norm(robust_ratio)) > 0.45:
                continue
            equations.append((first, second, robust_ratio, float(np.count_nonzero(overlap))))

    gains = np.zeros((len(session.frames), 3), dtype=np.float64)
    if equations:
        rows = []
        for first, second, _, weight in equations:
            row = np.zeros(len(session.frames), dtype=np.float64)
            row[first] = -math.sqrt(weight)
            row[second] = math.sqrt(weight)
            rows.append(row)
        anchor = np.zeros(len(session.frames), dtype=np.float64)
        anchor[0] = 10.0
        rows.append(anchor)
        # Keep the correction close to neutral when overlap content is not
        # perfectly registered. Exposure compensation must not amplify
        # geometric errors into clipped highlights.
        regularization = 4.0
        for frame_index in range(len(session.frames)):
            row = np.zeros(len(session.frames), dtype=np.float64)
            row[frame_index] = regularization
            rows.append(row)
        for channel in range(3):
            values = []
            for first, second, ratio, weight in equations:
                values.append(float(ratio[channel]) * math.sqrt(weight))
            values.append(0.0)
            values.extend([0.0] * len(session.frames))
            solution, *_ = np.linalg.lstsq(np.asarray(rows), np.asarray(values), rcond=None)
            gains[:, channel] = np.clip(solution, math.log(0.80), math.log(1.25))
    multiplicative = np.exp(gains)
    report = {
        "method": "pairwise median log-ratio over projected overlaps",
        "source": "SIFT/RANSAC inlier points" if used_correspondences else "projected overlap",
        "pairsUsed": len(equations),
        "regularization": 4.0,
        "gainLimits": [0.80, 1.25],
        "gains": multiplicative.tolist(),
        "limitations": [
            "does not correct local illumination gradients",
            "does not recover clipped highlights or shadows",
            "overlap content changes from parallax can bias a pair",
        ],
    }
    return multiplicative, report


def compose_anti_ghost(
    session: SessionInput,
    *,
    output_size: tuple[int, int],
    refined_quaternions: tuple[Quaternion, ...] | None = None,
    exposure_gains: np.ndarray | None = None,
) -> tuple[Image.Image, np.ndarray, np.ndarray, dict[str, Any]]:
    """Selects one consistent source in conflicting overlaps.

    This avoids averaging two shifted copies of the same object. Smoothness is
    retained through the center-weight score, while disagreement suppresses
    ghosting instead of creating a second contour.
    """
    width, height = output_size
    vectors = _equirectangular_vectors(width, height)
    consensus = np.zeros((vectors.shape[0], 3), dtype=np.float64)
    consensus_weights = np.zeros(vectors.shape[0], dtype=np.float64)
    rendered: list[tuple[np.ndarray, np.ndarray, np.ndarray]] = []
    for index, frame in enumerate(session.frames):
        if not frame.path.exists():
            rendered.append((np.empty((0, 3)), np.empty(0, dtype=np.int64), np.empty(0)))
            continue
        quaternion = refined_quaternions[index] if refined_quaternions else frame.quaternion
        pixels, indices, source_weights = _project_frame(
            frame, vectors, session.horizontal_fov, session.vertical_fov, quaternion
        )
        if exposure_gains is not None:
            pixels = np.clip(pixels * exposure_gains[index][None, :], 0, 1)
        rendered.append((pixels.astype(np.float64), indices, source_weights))
        consensus[indices] += pixels * source_weights[:, None]
        consensus_weights[indices] += source_weights
    valid_consensus = consensus_weights > 0
    consensus[valid_consensus] /= consensus_weights[valid_consensus, None]

    selected = np.zeros((vectors.shape[0], 3), dtype=np.float64)
    selected_score = np.full(vectors.shape[0], -np.inf, dtype=np.float64)
    coverage = np.zeros(vectors.shape[0], dtype=np.uint16)
    for pixels, indices, source_weights in rendered:
        if not len(indices):
            continue
        disagreement = np.mean(np.abs(pixels - consensus[indices]), axis=1)
        # A source must be central and agree with the local consensus. The
        # exponential term rejects duplicate contours while retaining smooth
        # transitions in areas where sources are aligned.
        score = source_weights * np.exp(-disagreement / 0.075)
        replace = score > selected_score[indices]
        chosen = indices[replace]
        selected[chosen] = pixels[replace]
        selected_score[chosen] = score[replace]
        coverage[indices] += 1
    valid_output = selected_score > -np.inf
    output = np.zeros_like(selected)
    output[valid_output] = selected[valid_output]
    report = {
        "blendMode": "anti-ghost",
        "photographsProcessed": sum(bool(len(item[1])) for item in rendered),
        "projectedPixelPercent": float(np.count_nonzero(valid_output) * 100 / valid_output.size),
        "unfilledPixelPercent": float(np.count_nonzero(~valid_output) * 100 / valid_output.size),
        "maximumContributionsPerPixel": int(coverage.max(initial=0)),
        "warnings": [
            "seleciona uma fonte por pixel em sobreposições conflitantes",
            "não corrige parallax; reduz sua duplicação visual",
        ],
    }
    return (
        Image.fromarray(np.clip(output.reshape(height, width, 3) * 255, 0, 255).astype(np.uint8), "RGB"),
        coverage,
        valid_output.reshape(height, width),
        report,
    )


def diagnose_visual_matches(
    session: SessionInput,
    output_dir: Path,
    *,
    max_points: int = 300,
    angular_inlier_limit: float = 12.0,
    max_visualizations: int = 12,
) -> dict[str, Any]:
    """Writes pairwise feature diagnostics without changing any pose."""
    output_dir.mkdir(parents=True, exist_ok=True)
    images = {
        index: _load_oriented_image(frame.path)
        for index, frame in enumerate(session.frames)
        if frame.path.exists()
    }
    features = {
        index: _image_descriptors(image, max_points=max_points)
        for index, image in images.items()
    }
    pairs: list[dict[str, Any]] = []
    for first in range(len(session.frames)):
        if first not in features:
            continue
        for second in range(first + 1, len(session.frames)):
            if second not in features:
                continue
            axis_first = camera_optical_axis_global(session.frames[first].quaternion)
            axis_second = camera_optical_axis_global(session.frames[second].quaternion)
            axis_angle = math.degrees(
                math.acos(float(np.clip(np.dot(axis_first, axis_second), -1, 1)))
            )
            if axis_angle > max(session.horizontal_fov, session.vertical_fov) * 1.1:
                continue
            matches = _match_descriptors(*features[first], *features[second])
            if matches:
                first_points, second_points = features[first][0], features[second][0]
                first_rays = _rotate_vectors(
                    _local_rays(
                        first_points[[match[0] for match in matches]],
                        images[first].shape,
                        session.horizontal_fov,
                        session.vertical_fov,
                    ),
                    session.frames[first].quaternion,
                )
                second_rays = _rotate_vectors(
                    _local_rays(
                        second_points[[match[1] for match in matches]],
                        images[second].shape,
                        session.horizontal_fov,
                        session.vertical_fov,
                    ),
                    session.frames[second].quaternion,
                )
                errors = np.degrees(
                    np.arccos(np.clip(np.sum(first_rays * second_rays, axis=1), -1, 1))
                )
            else:
                errors = np.empty(0, dtype=np.float64)
            pairs.append({
                "firstFrame": first,
                "secondFrame": second,
                "opticalAxisAngleDegrees": axis_angle,
                "rawMatches": len(matches),
                "angularInliers": int(np.count_nonzero(errors <= angular_inlier_limit)),
                "medianAngularErrorDegrees": float(np.median(errors)) if len(errors) else None,
                "p90AngularErrorDegrees": float(np.percentile(errors, 90)) if len(errors) else None,
                "minimumAngularErrorDegrees": float(np.min(errors)) if len(errors) else None,
                "matches": matches,
                "firstPoints": features[first][0].tolist(),
                "secondPoints": features[second][0].tolist(),
            })

    ranked = sorted(pairs, key=lambda item: (item["angularInliers"], item["rawMatches"]), reverse=True)
    for visualization_index, pair in enumerate(ranked[:max_visualizations]):
        first = pair["firstFrame"]
        second = pair["secondFrame"]
        left = Image.fromarray(np.clip(images[first] * 255, 0, 255).astype(np.uint8)).resize((640, 480))
        right = Image.fromarray(np.clip(images[second] * 255, 0, 255).astype(np.uint8)).resize((640, 480))
        canvas = Image.new("RGB", (1280, 480), "black")
        canvas.paste(left, (0, 0))
        canvas.paste(right, (640, 0))
        draw = ImageDraw.Draw(canvas)
        first_points = np.asarray(pair["firstPoints"], dtype=np.float32)
        second_points = np.asarray(pair["secondPoints"], dtype=np.float32)
        source_first_shape = images[first].shape
        source_second_shape = images[second].shape
        first_width = source_first_shape[1]
        first_height = source_first_shape[0]
        second_width = source_second_shape[1]
        second_height = source_second_shape[0]
        for match in pair["matches"]:
            first_point = first_points[match[0]]
            second_point = second_points[match[1]]
            x1 = float(first_point[0]) / max(1, first_width - 1) * 640
            y1 = float(first_point[1]) / max(1, first_height - 1) * 480
            x2 = 640 + float(second_point[0]) / max(1, second_width - 1) * 640
            y2 = float(second_point[1]) / max(1, second_height - 1) * 480
            draw.line((x1, y1, x2, y2), fill=(255, 220, 40), width=1)
            draw.ellipse((x1 - 3, y1 - 3, x1 + 3, y1 + 3), outline=(0, 255, 0), width=1)
            draw.ellipse((x2 - 3, y2 - 3, x2 + 3, y2 + 3), outline=(0, 255, 0), width=1)
        canvas.save(output_dir / f"match_pair_{visualization_index + 1:02d}_{first + 1}_{second + 1}.jpg", quality=90)
        pair["visualization"] = str(output_dir / f"match_pair_{visualization_index + 1:02d}_{first + 1}_{second + 1}.jpg")

    for pair in pairs:
        pair.pop("matches", None)
        pair.pop("firstPoints", None)
        pair.pop("secondPoints", None)
    report = {
        "framesAnalyzed": len(images),
        "pairsAnalyzed": len(pairs),
        "angularInlierLimitDegrees": angular_inlier_limit,
        "pairs": pairs,
        "notes": [
            "matches são descritores locais simples, não garantia de correspondência",
            "inliers angulares dependem do FOV e dos quaternions persistidos",
            "nenhuma orientação foi alterada por este diagnóstico",
        ],
    }
    (output_dir / "visual_match_report.json").write_text(
        json.dumps(report, indent=2, ensure_ascii=False), encoding="utf-8"
    )
    return report


def compose_equirectangular(
    session: SessionInput,
    *,
    output_size: tuple[int, int] = (2048, 1024),
    refined_quaternions: tuple[Quaternion, ...] | None = None,
    refinement_diagnostics: list[dict[str, float]] | None = None,
    blend_mode: str = "blend",
    exposure_gains: np.ndarray | None = None,
    exposure_report: dict[str, Any] | None = None,
    refinement_method: str | None = None,
) -> tuple[Image.Image, np.ndarray, np.ndarray, dict[str, Any]]:
    width, height = output_size
    if width <= 0 or height <= 0:
        raise ValueError("dimensões de saída inválidas")
    if not (0 < session.horizontal_fov < 180 and 0 < session.vertical_fov < 180):
        raise ValueError("FOV deve estar entre 0 e 180 graus")
    if blend_mode == "anti-ghost":
        return compose_anti_ghost(
            session,
            output_size=output_size,
            refined_quaternions=refined_quaternions,
            exposure_gains=exposure_gains,
        )
    if blend_mode not in {"blend", "max", "seam"}:
        raise ValueError("blend_mode deve ser 'blend', 'max', 'seam' ou 'anti-ghost'")

    vectors = _equirectangular_vectors(width, height)
    accumulator = np.zeros((vectors.shape[0], 3), dtype=np.float64)
    weights = np.zeros(vectors.shape[0], dtype=np.float64)
    best_weights = np.full(vectors.shape[0], -np.inf, dtype=np.float64)
    coverage_count = np.zeros(vectors.shape[0], dtype=np.uint16)
    warnings = list(session.warnings)
    processed = 0

    for frame_index, frame in enumerate(session.frames):
        if not frame.path.exists():
            warnings.append(f"imagem ausente: {frame.path}")
            continue
        quaternion = (
            refined_quaternions[frame_index]
            if refined_quaternions is not None
            else frame.quaternion
        )
        pixels, indices, center_weight = _project_frame(
            frame, vectors, session.horizontal_fov, session.vertical_fov, quaternion
        )
        if not len(indices):
            warnings.append(f"imagem sem interseção válida: {frame.path.name}")
            continue
        if exposure_gains is not None:
            pixels = np.clip(
                pixels * exposure_gains[frame_index][None, :], 0.0, 1.0
            )
        if blend_mode == "max":
            current = best_weights[indices]
            replace = center_weight > current
            selected_indices = indices[replace]
            accumulator[selected_indices] = pixels[replace]
            best_weights[selected_indices] = center_weight[replace]
            weights[selected_indices] = center_weight[replace]
        elif blend_mode == "seam":
            existing = weights[indices] > 0
            adjusted_weight = center_weight.copy()
            if np.any(existing):
                existing_indices = indices[existing]
                current = accumulator[existing_indices] / weights[existing_indices, None]
                disagreement = np.mean(
                    np.abs(pixels[existing] - current), axis=1
                )
                # Keep well-aligned pixels and suppress visibly conflicting
                # projections without cutting a hard seam.
                agreement = np.exp(-disagreement / 0.18)
                # Keep a floor so disagreement changes the seam gradually
                # instead of creating rectangular holes or hard cut-outs.
                adjusted_weight[existing] *= 0.25 + 0.75 * agreement
            accumulator[indices] += pixels.astype(np.float64) * adjusted_weight[:, None]
            weights[indices] += adjusted_weight
        else:
            accumulator[indices] += pixels.astype(np.float64) * center_weight[:, None]
            weights[indices] += center_weight
        coverage_count[indices] += 1
        processed += 1

    output = np.zeros_like(accumulator)
    valid_output = weights > 0
    output[valid_output] = accumulator[valid_output] / weights[valid_output, None]
    output_image = Image.fromarray(
        np.clip(output.reshape(height, width, 3) * 255, 0, 255).astype(np.uint8),
        mode="RGB",
    )
    report = {
        "photographsProcessed": processed,
        "orientationsProvided": len(session.frames),
        "fovHorizontal": session.horizontal_fov,
        "fovVertical": session.vertical_fov,
        "panoramaWidth": width,
        "panoramaHeight": height,
        "projectedPixelPercent": float(np.count_nonzero(valid_output) * 100 / valid_output.size),
        "unfilledPixelPercent": float(np.count_nonzero(~valid_output) * 100 / valid_output.size),
        "maximumContributionsPerPixel": int(coverage_count.max(initial=0)),
        "blendMode": blend_mode,
        "warnings": warnings,
        "orientationConvention": {
            "quaternion": "recorded q maps camera-local vectors to global vectors",
            "opticalAxis": "camera-local -Z",
            "equirectangular": "heading increases from +Y toward +X; elevation +Z",
            "exif": "Pillow exif_transpose applied once before reprojection",
        },
    }
    if refined_quaternions is not None:
        report["poseRefinement"] = {
            "method": refinement_method or "external refined orientations",
            "status": "applied",
            "frames": refinement_diagnostics or [],
            "limitations": [
                "local correction only; does not solve parallax",
                "FOV and lens distortion remain approximate",
            ],
        }
    if exposure_report is not None:
        report["exposureCompensation"] = exposure_report
    return output_image, coverage_count, valid_output.reshape(height, width), report


def write_outputs(
    output_image: Image.Image,
    coverage_count: np.ndarray,
    valid_mask: np.ndarray,
    report: dict[str, Any],
    output_dir: Path,
) -> None:
    output_dir.mkdir(parents=True, exist_ok=True)
    output_image.save(output_dir / "panorama_preview.jpg", quality=92, subsampling=0)
    Image.fromarray((valid_mask.astype(np.uint8) * 255), mode="L").save(
        output_dir / "coverage_mask.png"
    )
    coverage_array = (
        coverage_count.reshape(valid_mask.shape)
        if coverage_count.size == valid_mask.size
        else coverage_count
    )
    overlap = np.clip(
        coverage_array.astype(np.float32)
        / max(1, int(coverage_array.max()))
        * 255,
        0,
        255,
    )
    Image.fromarray(overlap.astype(np.uint8), mode="L").save(
        output_dir / "overlap_map.png"
    )
    (output_dir / "stitching_report.json").write_text(
        json.dumps(report, indent=2, ensure_ascii=False), encoding="utf-8"
    )
