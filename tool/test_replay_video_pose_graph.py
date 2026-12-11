"""Small independent sanity cases for the offline graph replayer."""

import math
import unittest

from replay_video_pose_graph import distance, replay, rotate


class ReplayTests(unittest.TestCase):
    def test_terminal_conflict_reduces_visual_residual_without_erasing_prior(self):
        angle = math.radians(24)
        rotation = (math.cos(angle/2), 0, 0, math.sin(angle/2))
        identity = (1.0, 0.0, 0.0, 0.0)
        ray = (1.0, 0.0, 0.0)
        data = {
            "schemaVersion": 1,
            "optimizer": "video_rotation_refinement_28_sweeps_huber_3_passes",
            "nodes": [{"originalQuaternion": identity, "sensorConfidence": 1.0}] * 2,
            "components": [[0, 1]],
            "edges": [{"from": 0, "to": 1, "kind": "temporal_lk", "weight": 48,
                       "rotation": rotation, "bearings": [[ray, rotate(rotation, ray)]]}],
        }
        result = replay(data)
        self.assertAlmostEqual(result["angularResidualBeforeDegrees"], 24.0, places=5)
        self.assertLess(result["angularResidualAfterDegrees"], 24.0)
        self.assertGreater(result["correctionMaxDegrees"], 0.0)
        self.assertLess(result["correctionMaxDegrees"], 24.0)
        self.assertAlmostEqual(result["correctionMaxDegrees"] + result["angularResidualAfterDegrees"], 24.0, places=4)
        self.assertAlmostEqual(distance(identity, identity), 0.0)


if __name__ == "__main__":
    unittest.main()
