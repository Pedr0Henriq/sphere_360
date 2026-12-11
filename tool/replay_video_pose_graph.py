"""Replay the video rotation optimizer from pose_graph_replay.json, without video decoding.

Only a baseline that matches the Android metrics should be used for counterfactuals.
"""

import argparse
import json
import math
from pathlib import Path


def normalized(q):
    length = math.sqrt(sum(v * v for v in q))
    return tuple(v / length for v in q)


def conjugate(q):
    return (q[0], -q[1], -q[2], -q[3])


def multiply(a, b):
    w, x, y, z = a
    p, u, v, t = b
    return normalized((w*p-x*u-y*v-z*t, w*u+x*p+y*t-z*v,
                       w*v-x*t+y*p+z*u, w*t+x*v-y*u+z*p))


def rotate(q, v):
    w, x, y, z = q
    a, b, c = v
    tx, ty, tz = 2*(y*c-z*b), 2*(z*a-x*c), 2*(x*b-y*a)
    return (a+w*tx+y*tz-z*ty, b+w*ty+z*tx-x*tz, c+w*tz+x*ty-y*tx)


def slerp(a, b, t):
    d = sum(x*y for x, y in zip(a, b))
    if d < 0:
        b = tuple(-x for x in b)
        d = -d
    if d > .9995:
        return normalized(tuple(x+(y-x)*t for x, y in zip(a, b)))
    theta = math.acos(max(-1.0, min(1.0, d)))
    sine = math.sin(theta)
    return tuple((x*math.sin((1-t)*theta)+y*math.sin(t*theta))/sine
                 for x, y in zip(a, b))


def distance(a, b):
    dot = abs(sum(x*y for x, y in zip(a, b)))
    return math.degrees(2*math.acos(min(1.0, max(0.0, dot))))


def edge_residual(edge, poses):
    rotation = multiply(conjugate(poses[edge["to"]]), poses[edge["from"]])
    residuals = []
    for a, b in edge["bearings"]:
        transformed = rotate(rotation, a)
        residuals.append(math.degrees(math.acos(min(1.0, max(-1.0,
            sum(x*y for x, y in zip(transformed, b)))))))
    return sum(residuals)/len(residuals)


def optimize(original, edges, confidence):
    poses = list(original)
    for _ in range(28):
        for edge in edges:
            source, target = edge["from"], edge["to"]
            alpha = min(.75, max(.15, edge["weight"]/(edge["weight"]+12.0)))
            if target != 0:
                proposal = slerp(poses[target], multiply(poses[source],
                    conjugate(edge["rotation"])), alpha)
                poses[target] = normalized(slerp(proposal, original[target],
                    .07*confidence[target]))
            if source != 0:
                proposal = slerp(poses[source], multiply(poses[target],
                    edge["rotation"]), alpha)
                poses[source] = normalized(slerp(proposal, original[source],
                    .07*confidence[source]))
        poses[0] = original[0]
    return poses


def replay(data, reverse_edges=False):
    if data["schemaVersion"] != 1 or data["optimizer"] != "video_rotation_refinement_28_sweeps_huber_3_passes":
        raise ValueError("Unsupported replay schema or optimizer")
    original = [tuple(n["originalQuaternion"]) for n in data["nodes"]]
    confidence = [n["sensorConfidence"] for n in data["nodes"]]
    edges = list(reversed(data["edges"])) if reverse_edges else data["edges"]
    refined = list(original)
    for component in data["components"]:
        lookup = {global_id: local_id for local_id, global_id in enumerate(component)}
        selected = [edge for edge in edges if edge["from"] in lookup]
        if not selected:
            continue
        for _ in range(3):
            constraints = []
            for edge in selected:
                error = edge_residual(edge, refined)
                weight = max(1, int(edge["weight"]*min(1.0, 1.0/max(error, 1e-6))))
                constraints.append({"from": lookup[edge["from"]],
                                    "to": lookup[edge["to"]],
                                    "rotation": edge["rotation"], "weight": weight})
            solution = optimize([original[i] for i in component], constraints,
                                [confidence[i] for i in component])
            for global_id, pose in zip(component, solution):
                refined[global_id] = pose
    corrections = [distance(a, b) for a, b in zip(original, refined)]
    residual_before = sum(edge_residual(e, original) for e in edges)/len(edges)
    residual_after = sum(edge_residual(e, refined) for e in edges)/len(edges)
    return {"correctionMaxDegrees": max(corrections),
            "angularResidualBeforeDegrees": residual_before,
            "angularResidualAfterDegrees": residual_after,
            "excessiveCorrectionNodes": [
                {"nodeId": i, "correctionDegrees": correction}
                for i, correction in enumerate(corrections) if correction >= 8]}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("replay_json", type=Path)
    parser.add_argument("--reverse-edges", action="store_true",
                        help="Diagnostic only; first verify the normal baseline")
    args = parser.parse_args()
    data = json.loads(args.replay_json.read_text())
    result = replay(data, args.reverse_edges)
    expected = data["expected"]
    if not args.reverse_edges:
        for key in ("correctionMaxDegrees", "angularResidualBeforeDegrees",
                    "angularResidualAfterDegrees"):
            if not math.isclose(result[key], expected[key], abs_tol=1e-4):
                raise SystemExit(f"Baseline mismatch for {key}: offline={result[key]}, Android={expected[key]}")
        expected_nodes = {n["nodeId"] for n in expected["excessiveCorrectionNodes"]}
        actual_nodes = {n["nodeId"] for n in result["excessiveCorrectionNodes"]}
        if expected_nodes != actual_nodes:
            raise SystemExit(f"Baseline mismatch for nodes >=8 degrees: {actual_nodes} vs {expected_nodes}")
        result["baselineVerified"] = True
    else:
        result["baselineVerified"] = False
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
