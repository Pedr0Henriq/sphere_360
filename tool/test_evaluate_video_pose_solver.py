"""Check order invariance and held-out connectivity on a small visual graph."""

import math
import unittest

from evaluate_video_pose_solver import candidate, connected, holdout_edges
from replay_video_pose_graph import distance, rotate


class CandidateSolverTests(unittest.TestCase):
    def test_reversing_constraints_preserves_solution_and_holdout_keeps_graph_connected(self):
        identity = (1.0, 0.0, 0.0, 0.0)
        angle = math.radians(8)
        rotation = (math.cos(angle/2), 0.0, 0.0, math.sin(angle/2))
        ray = (1.0, 0.0, 0.0)
        def edge(a, b, kind):
            return {"from": a, "to": b, "kind": kind, "weight": 20,
                    "rotation": rotation, "bearings": [[ray, rotate(rotation, ray)]]}
        data = {"nodes": [{"originalQuaternion": identity, "sensorConfidence": 1.0}
                          for _ in range(3)],
                "edges": [edge(0, 1, "temporal_lk"), edge(1, 2, "temporal_lk"),
                          edge(0, 2, "loop_orb")]}
        train, heldout = holdout_edges(3, data["edges"])
        self.assertEqual(1, len(heldout))
        self.assertTrue(connected(3, train))
        forward = candidate(data, data["edges"], 4, iterations=120)
        backward = candidate(data, data["edges"], 4, iterations=120, reverse_edges=True)
        self.assertLess(max(distance(a, b) for a, b in zip(forward, backward)), 1e-4)
        self.assertGreater(distance(identity, forward[1]), 0)


if __name__ == "__main__":
    unittest.main()
