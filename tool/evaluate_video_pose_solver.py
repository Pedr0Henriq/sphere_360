"""Compare a simultaneous, order-independent pose solver on saved video graph data.

Diagnostic experiment only: this does not change the Android optimizer or its gate.
"""

import argparse
import json
import math
from pathlib import Path

from replay_video_pose_graph import conjugate, distance, edge_residual, multiply, normalized


def connected(node_count, edges):
    neighbors = [[] for _ in range(node_count)]
    for e in edges:
        neighbors[e["from"]].append(e["to"])
        neighbors[e["to"]].append(e["from"])
    seen = {0}
    pending = [0]
    while pending:
        for node in neighbors[pending.pop()]:
            if node not in seen:
                seen.add(node)
                pending.append(node)
    return len(seen) == node_count


def holdout_edges(node_count, edges):
    """Keep every training node connected while reserving deterministic nonlocal edges."""
    training = list(edges)
    heldout = []
    candidates = [e for e in edges if e["kind"] in ("loop_orb", "cross_ring_orb")]
    for e in candidates[::5]:
        trial = [x for x in training if x is not e]
        if connected(node_count, trial):
            training = trial
            heldout.append(e)
    return training, heldout


def candidate(data, edges, prior_weight, iterations=240, reverse_edges=False):
    """Jacobi quaternion mean, one sensor term per node and three Huber passes.

    The current graph's first node stays anchored. All proposals read the same
    previous iteration, so changing edge insertion order cannot change the
    update apart from floating-point reduction noise.
    """
    original = [tuple(n["originalQuaternion"]) for n in data["nodes"]]
    confidence = [n["sensorConfidence"] for n in data["nodes"]]
    selected = list(reversed(edges)) if reverse_edges else edges
    poses = list(original)
    for _ in range(3):
        robust = [max(1, int(e["weight"] * min(1.0,
                    1.0/max(edge_residual(e, poses), 1e-6)))) for e in selected]
        for _ in range(iterations):
            sums = [[prior_weight*confidence[i]*value for value in original[i]]
                    for i in range(len(original))]
            for edge, weight in zip(selected, robust):
                source, target = edge["from"], edge["to"]
                rotation = edge["rotation"]
                for node, proposal in ((target, multiply(poses[source], conjugate(rotation))),
                                       (source, multiply(poses[target], rotation))):
                    if sum(a*b for a, b in zip(proposal, poses[node])) < 0:
                        proposal = tuple(-v for v in proposal)
                    for axis in range(4):
                        sums[node][axis] += weight * proposal[axis]
            next_poses = [original[0]] + [normalized(s) for s in sums[1:]]
            change = max(distance(a, b) for a, b in zip(poses, next_poses))
            poses = next_poses
            if change < 1e-5:
                break
    return poses


def metrics(original, refined, training, heldout):
    corrections = [distance(a, b) for a, b in zip(original, refined)]
    mean = lambda edges: sum(edge_residual(e, refined) for e in edges)/len(edges) if edges else None
    return {"maxCorrectionDegrees": max(corrections),
            "nodesAtOrAbove8Degrees": sum(x >= 8 for x in corrections),
            "node1370CorrectionDegrees": corrections[1370] if len(corrections)>1370 else None,
            "block1505to1512MaxDegrees": max(corrections[1505:1513]) if len(corrections)>1512 else None,
            "trainingResidualDegrees": mean(training),
            "heldoutResidualDegrees": mean(heldout)}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("replay_json", type=Path)
    parser.add_argument("--prior-weights", type=float, nargs="+", default=[.5, 1, 2, 4, 8, 12])
    args = parser.parse_args()
    data = json.loads(args.replay_json.read_text())
    n = len(data["nodes"])
    train, heldout = holdout_edges(n, data["edges"])
    if not connected(n, train) or not heldout:
        raise SystemExit("Unable to reserve connected-graph held-out visual edges")
    original = [tuple(node["originalQuaternion"]) for node in data["nodes"]]
    results = []
    for prior in args.prior_weights:
        if prior <= 0 or not math.isfinite(prior):
            raise SystemExit("Prior weights must be finite and positive")
        forward = candidate(data, train, prior)
        reverse = candidate(data, train, prior, reverse_edges=True)
        result = metrics(original, forward, train, heldout)
        result.update({"priorWeight": prior,
                       "orderDifferenceMaxDegrees": max(distance(a, b) for a, b in zip(forward, reverse))})
        results.append(result)
    print(json.dumps({"trainingEdges": len(train), "heldoutEdges":
                      [{"from": e["from"], "to": e["to"], "kind": e["kind"]} for e in heldout],
                      "diagnosticOnly": True, "results": results}, indent=2))


if __name__ == "__main__":
    main()
