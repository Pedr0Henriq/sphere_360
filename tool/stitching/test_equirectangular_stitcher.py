import json
import tempfile
import unittest
from pathlib import Path

import numpy as np
from PIL import Image
from PIL.ExifTags import Base

from equirectangular_stitcher import (
    FrameInput,
    Quaternion,
    SessionInput,
    compose_equirectangular,
    camera_optical_axis_global,
    load_session,
    refine_frame_orientations,
    refine_orientations_from_visual_matches,
    estimate_exposure_gains,
    write_outputs,
)


class EquirectangularStitcherTest(unittest.TestCase):
    def test_known_quaternion_axes(self):
        identity = camera_optical_axis_global(Quaternion(1, 0, 0, 0))
        self.assertTrue(np.allclose(identity, [0, 0, -1]))

        # A +90° rotation around X points the rear optical axis toward +Y,
        # which is heading 0° in the Dart convention.
        quarter_x = Quaternion(2**-0.5, 2**-0.5, 0, 0)
        self.assertTrue(np.allclose(camera_optical_axis_global(quarter_x), [0, 1, 0]))

    def test_identity_quaternion_projects_front_to_center(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "front.jpg"
            Image.new("RGB", (32, 16), (255, 0, 0)).save(path)
            session = SessionInput(
                "synthetic",
                (FrameInput(path, Quaternion(1, 0, 0, 0)),),
                90,
                90,
            )
            output, coverage, _, report = compose_equirectangular(
                session, output_size=(64, 32)
            )
            self.assertEqual(output.size, (64, 32))
            self.assertGreater(report["projectedPixelPercent"], 20)
            self.assertGreater(int(coverage.max()), 0)

    def test_empty_regions_remain_invalid(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "front.jpg"
            Image.new("RGB", (32, 16), (0, 255, 0)).save(path)
            session = SessionInput(
                "synthetic",
                (FrameInput(path, Quaternion(1, 0, 0, 0)),),
                30,
                30,
            )
            _, _, mask, report = compose_equirectangular(
                session, output_size=(64, 32)
            )
            self.assertTrue(np.any(~mask))
            self.assertGreater(report["unfilledPixelPercent"], 0)

    def test_two_overlapping_images_are_blended(self):
        with tempfile.TemporaryDirectory() as directory:
            first = Path(directory) / "first.jpg"
            second = Path(directory) / "second.jpg"
            Image.new("RGB", (32, 16), (255, 0, 0)).save(first)
            Image.new("RGB", (32, 16), (0, 0, 255)).save(second)
            session = SessionInput(
                "synthetic",
                (
                    FrameInput(first, Quaternion(1, 0, 0, 0)),
                    FrameInput(second, Quaternion(1, 0, 0, 0)),
                ),
                90,
                90,
            )
            _, coverage, _, report = compose_equirectangular(
                session, output_size=(64, 32)
            )
            self.assertGreater(int(coverage.max()), 1)
            self.assertEqual(report["photographsProcessed"], 2)

    def test_max_blend_mode_selects_one_source_without_error(self):
        with tempfile.TemporaryDirectory() as directory:
            first = Path(directory) / "first.jpg"
            second = Path(directory) / "second.jpg"
            Image.new("RGB", (32, 16), (255, 0, 0)).save(first)
            Image.new("RGB", (32, 16), (0, 0, 255)).save(second)
            session = SessionInput(
                "synthetic",
                (
                    FrameInput(first, Quaternion(1, 0, 0, 0)),
                    FrameInput(second, Quaternion(1, 0, 0, 0)),
                ),
                90,
                90,
            )
            _, coverage, _, report = compose_equirectangular(
                session, output_size=(64, 32), blend_mode="max"
            )
            self.assertGreater(int(coverage.max()), 1)
            self.assertEqual(report["blendMode"], "max")

    def test_seam_blend_mode_is_supported(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "same.jpg"
            Image.new("RGB", (32, 16), (120, 100, 80)).save(path)
            session = SessionInput(
                "synthetic",
                (FrameInput(path, Quaternion(1, 0, 0, 0)),),
                90,
                90,
            )
            _, _, _, report = compose_equirectangular(
                session, output_size=(32, 16), blend_mode="seam"
            )
            self.assertEqual(report["blendMode"], "seam")

    def test_anti_ghost_mode_is_supported(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "same.jpg"
            Image.new("RGB", (32, 16), (120, 100, 80)).save(path)
            session = SessionInput("synthetic", (FrameInput(path, Quaternion(1, 0, 0, 0)),), 90, 90)
            _, _, _, report = compose_equirectangular(
                session, output_size=(32, 16), blend_mode="anti-ghost"
            )
            self.assertEqual(report["blendMode"], "anti-ghost")

    def test_exposure_estimation_returns_neutral_gains_for_identical_frames(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "same.jpg"
            Image.new("RGB", (32, 16), (120, 100, 80)).save(path)
            session = SessionInput(
                "synthetic",
                (
                    FrameInput(path, Quaternion(1, 0, 0, 0)),
                    FrameInput(path, Quaternion(1, 0, 0, 0)),
                ),
                90,
                90,
            )
            gains, report = estimate_exposure_gains(session, sample_size=(32, 16))
            self.assertEqual(report["pairsUsed"], 1)
            self.assertTrue(np.allclose(gains, 1.0, atol=0.01))

    def test_manifest_requires_real_quaternions(self):
        with tempfile.TemporaryDirectory() as directory:
            session_dir = Path(directory)
            (session_dir / "session.json").write_text(
                json.dumps(
                    {
                        "id": "real",
                        "horizontalFov": 79.1,
                        "verticalFov": 95.51,
                        "frames": [{"path": "frame_1.jpg"}],
                    }
                ),
                encoding="utf-8",
            )
            with self.assertRaises(ValueError):
                load_session(session_dir)

    def test_android_absolute_paths_are_remapped_to_copied_session(self):
        with tempfile.TemporaryDirectory() as directory:
            session_dir = Path(directory)
            Image.new("RGB", (8, 4), (20, 30, 40)).save(session_dir / "frame_1.jpg")
            (session_dir / "session.json").write_text(
                json.dumps(
                    {
                        "id": "android-path",
                        "horizontalFov": 79.1,
                        "verticalFov": 95.51,
                        "frames": [
                            {
                                "path": "/data/data/example/app_flutter/sessions/frame_1.jpg",
                                "orientation": {
                                    "w": 1,
                                    "x": 0,
                                    "y": 0,
                                    "z": 0,
                                    "timestampNanos": 1,
                                },
                            }
                        ],
                    }
                ),
                encoding="utf-8",
            )

            session = load_session(session_dir)

            self.assertEqual(session.frames[0].path, session_dir / "frame_1.jpg")
            self.assertTrue(any("remapeado" in warning for warning in session.warnings))

    def test_exif_orientation_is_applied_once(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "rotated.jpg"
            image = Image.new("RGB", (8, 4), (100, 120, 140))
            exif = image.getexif()
            exif[Base.Orientation] = 6
            image.save(path, exif=exif)
            from equirectangular_stitcher import _load_oriented_image

            oriented = _load_oriented_image(path)
            self.assertEqual(oriented.shape[:2], (8, 4))

    def test_output_files_are_deterministic_for_same_input(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "front.jpg"
            Image.new("RGB", (32, 16), (255, 255, 0)).save(path)
            session = SessionInput(
                "synthetic",
                (FrameInput(path, Quaternion(1, 0, 0, 0)),),
                90,
                90,
            )
            first = compose_equirectangular(session, output_size=(32, 16))[0]
            second = compose_equirectangular(session, output_size=(32, 16))[0]
            self.assertEqual(np.array_equal(np.asarray(first), np.asarray(second)), True)

    def test_refinement_is_deterministic_and_preserves_frame_count(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "front.jpg"
            Image.new("RGB", (32, 16), (255, 255, 0)).save(path)
            session = SessionInput(
                "synthetic",
                (FrameInput(path, Quaternion(1, 0, 0, 0)),),
                90,
                90,
            )
            first, first_diagnostics = refine_frame_orientations(
                session, output_size=(32, 16)
            )
            second, second_diagnostics = refine_frame_orientations(
                session, output_size=(32, 16)
            )
            self.assertEqual(first, second)
            self.assertEqual(first_diagnostics, second_diagnostics)
            self.assertEqual(len(first), 1)

    def test_visual_refinement_without_features_is_safe(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "flat.jpg"
            Image.new("RGB", (32, 16), (80, 80, 80)).save(path)
            session = SessionInput(
                "synthetic",
                (FrameInput(path, Quaternion(1, 0, 0, 0)),),
                90,
                90,
            )
            poses, diagnostics = refine_orientations_from_visual_matches(session)
            self.assertEqual(poses, (Quaternion(1, 0, 0, 0),))
            self.assertEqual(diagnostics[0]["matches"], 0)
            self.assertFalse(diagnostics[0]["accepted"])


if __name__ == "__main__":
    unittest.main()
