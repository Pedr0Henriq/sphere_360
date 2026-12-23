import 'dart:math' as math;

import '../../orientation/sphere_orientation.dart';
import '../coverage/sphere_coverage_estimator.dart';
import '../guidance/sphere_capture_guide.dart';

class SphereOverlapPair {
  const SphereOverlapPair({
    required this.firstId,
    required this.secondId,
    required this.firstSampleCount,
    required this.secondSampleCount,
    required this.sharedSampleCount,
    required this.sharedOverFirst,
    required this.sharedOverSecond,
    required this.sharedOverSmaller,
    required this.isEdge,
  });

  final String firstId;
  final String secondId;
  final int firstSampleCount;
  final int secondSampleCount;
  final int sharedSampleCount;
  final double sharedOverFirst;
  final double sharedOverSecond;
  final double sharedOverSmaller;
  final bool isEdge;
}

class SphereOverlapGraphReport {
  const SphereOverlapGraphReport({
    required this.vertexCount,
    required this.edgeCount,
    required this.connectedComponents,
    required this.componentIds,
    required this.isolatedIds,
    required this.pairs,
    required this.averageConnectedOverlap,
    required this.minimumConnectedOverlap,
    required this.maximumDisconnectedOverlap,
    required this.minimumPairOverlap,
  });

  final int vertexCount;
  final int edgeCount;
  final int connectedComponents;
  final List<List<String>> componentIds;
  final List<String> isolatedIds;
  final List<SphereOverlapPair> pairs;
  final double? averageConnectedOverlap;
  final double? minimumConnectedOverlap;
  final double? maximumDisconnectedOverlap;
  final double minimumPairOverlap;

  bool get isConnected => vertexCount > 0 && connectedComponents == 1;
}

class SphereCaptureValidationReport {
  const SphereCaptureValidationReport({
    required this.sampleCount,
    required this.report,
  });

  final int sampleCount;
  final SphereCoverageReport report;
}

class SphereCapturePlan {
  const SphereCapturePlan({
    required this.requestedMaximum,
    required this.initialHeading,
    required this.roll,
    required this.targets,
    required this.orientations,
    required this.report,
    required this.graph,
    required this.isValid,
    required this.criteria,
  });

  final int requestedMaximum;
  final double initialHeading;
  final double roll;
  final List<SphereCaptureTarget> targets;
  final List<SphereOrientation> orientations;
  final SphereCoverageReport report;
  final SphereOverlapGraphReport graph;
  final bool isValid;
  final Map<String, bool> criteria;

  int get targetCount => targets.length;
  int get connectedComponents => graph.connectedComponents;
  int get overlapEdges => graph.edgeCount;
}

/// Deterministic, approximate optimizer for spherical capture directions.
///
/// The greedy phase prioritizes new coverage, then useful shared area, and
/// finally overlap with the already selected connected set. It is a heuristic
/// and does not guarantee a global optimum.
class SphereCaptureOptimizer {
  SphereCaptureOptimizer({
    required this.horizontalFov,
    required this.verticalFov,
    this.desiredOverlap = 0.25,
    this.minimumPairOverlap,
    this.sampleCount = 1024,
    this.candidateCount = 384,
    this.minimumCoverage = 0.95,
  }) : _estimator = SphereCoverageEstimator(
         horizontalFov: horizontalFov,
         verticalFov: verticalFov,
         sampleCount: sampleCount,
       ) {
    if (desiredOverlap <= 0 || desiredOverlap >= 1) {
      throw ArgumentError.value(desiredOverlap, 'desiredOverlap');
    }
    if (minimumPairOverlap != null &&
        (minimumPairOverlap! <= 0 || minimumPairOverlap! >= 1)) {
      throw ArgumentError.value(minimumPairOverlap, 'minimumPairOverlap');
    }
    if (candidateCount <= 0) {
      throw ArgumentError.value(candidateCount, 'candidateCount');
    }
    if (minimumCoverage <= 0 || minimumCoverage > 1) {
      throw ArgumentError.value(minimumCoverage, 'minimumCoverage');
    }
  }

  final double horizontalFov;
  final double verticalFov;
  final double desiredOverlap;
  final double? minimumPairOverlap;
  final int sampleCount;
  final int candidateCount;
  final double minimumCoverage;

  final SphereCoverageEstimator _estimator;

  double get effectiveMinimumPairOverlap =>
      minimumPairOverlap ?? desiredOverlap;

  /// Exposes the existing camera-direction convention to offline experiments
  /// without changing the optimizer's candidate generation.
  static SphereOrientation orientationForDirection({
    required double heading,
    required double elevation,
    double roll = 0,
  }) {
    return _orientationForDirection(
      heading: heading,
      elevation: elevation,
      roll: roll,
    );
  }

  SphereCapturePlan optimize({
    required int maximumPhotographs,
    double initialHeading = 0,
    double roll = 0,
  }) {
    if (maximumPhotographs <= 0) {
      throw ArgumentError.value(maximumPhotographs, 'maximumPhotographs');
    }

    final candidates = _generateCandidates(
      initialHeading: initialHeading,
      roll: roll,
    );
    final selected = <_Candidate>[];
    final observationCounts = List<int>.filled(sampleCount, 0);

    for (var step = 0; step < maximumPhotographs; step++) {
      final hasConnectedCandidate =
          selected.isNotEmpty &&
          candidates.any(
            (candidate) =>
                !selected.contains(candidate) &&
                _bestOverlap(candidate, selected) >=
                    effectiveMinimumPairOverlap,
          );

      _Candidate? best;
      var bestScore = double.negativeInfinity;

      for (final candidate in candidates) {
        if (selected.contains(candidate)) continue;

        var newSamples = 0;
        var sharedSamples = 0;
        for (final index in candidate.coverage) {
          if (observationCounts[index] == 0) {
            newSamples++;
          } else {
            sharedSamples++;
          }
        }

        final neighborOverlap = _bestOverlap(candidate, selected);
        final isConnected =
            selected.isEmpty || neighborOverlap >= effectiveMinimumPairOverlap;

        // Once a connected continuation exists, do not create a new island.
        if (hasConnectedCandidate && !isConnected) continue;

        final usefulRedundancy = sharedSamples * (0.15 + desiredOverlap * 0.35);
        final connectivityBonus = neighborOverlap * sampleCount * 0.10;
        final score = newSamples + usefulRedundancy + connectivityBonus;

        if (score > bestScore) {
          bestScore = score;
          best = candidate;
        }
      }

      if (best == null) break;
      selected.add(best);
      for (final index in best.coverage) {
        observationCounts[index]++;
      }
    }

    final targets = <SphereCaptureTarget>[];
    final orientations = <SphereOrientation>[];
    for (var index = 0; index < selected.length; index++) {
      final candidate = selected[index];
      targets.add(
        SphereCaptureTarget(
          id: 'optimized_${index.toString().padLeft(3, '0')}',
          heading: candidate.heading,
          elevation: candidate.elevation,
        ),
      );
      orientations.add(candidate.orientation);
    }

    final report = _estimator.estimate(orientations);
    final graph = _buildOverlapGraph(selected, targets);
    final criteria = <String, bool>{
      'coverage': report.coverageFraction >= minimumCoverage,
      'connected': graph.isConnected,
      'minimumPairOverlap':
          graph.edgeCount > 0 &&
          (graph.minimumConnectedOverlap ?? 0) >= effectiveMinimumPairOverlap,
      'noIsolatedPhotographs': graph.isolatedIds.isEmpty,
      'withinLimit': targets.length <= maximumPhotographs,
    };

    return SphereCapturePlan(
      requestedMaximum: maximumPhotographs,
      initialHeading: initialHeading,
      roll: roll,
      targets: List.unmodifiable(targets),
      orientations: List.unmodifiable(orientations),
      report: report,
      graph: graph,
      isValid: criteria.values.every((value) => value),
      criteria: Map.unmodifiable(criteria),
    );
  }

  List<SphereCapturePlan> compare({
    Iterable<int> maximums = const [16, 20, 24, 28, 36],
    double initialHeading = 0,
    double roll = 0,
  }) {
    return List.unmodifiable(
      maximums.map(
        (maximum) => optimize(
          maximumPhotographs: maximum,
          initialHeading: initialHeading,
          roll: roll,
        ),
      ),
    );
  }

  List<SphereCaptureValidationReport> validate(
    SphereCapturePlan plan, {
    Iterable<int> sampleCounts = const [1024, 4096, 16384],
    double samplingPhase = 0.173,
    double azimuthOffsetRadians = 0.37,
  }) {
    return List.unmodifiable(
      sampleCounts.map((count) {
        final estimator = SphereCoverageEstimator(
          horizontalFov: horizontalFov,
          verticalFov: verticalFov,
          sampleCount: count,
          samplingPhase: samplingPhase,
          azimuthOffsetRadians: azimuthOffsetRadians,
        );
        return SphereCaptureValidationReport(
          sampleCount: count,
          report: estimator.estimate(plan.orientations),
        );
      }),
    );
  }

  /// Builds the same normalized overlap graph used by a plan, which is useful
  /// for testing or inspecting a manually supplied distribution.
  SphereOverlapGraphReport analyzeGraph({
    required List<SphereCaptureTarget> targets,
    required List<SphereOrientation> orientations,
  }) {
    if (targets.length != orientations.length) {
      throw ArgumentError('targets e orientations devem ter o mesmo tamanho');
    }

    final candidates = [
      for (var index = 0; index < targets.length; index++)
        _Candidate(
          heading: targets[index].heading,
          elevation: targets[index].elevation,
          orientation: orientations[index],
          coverage: _estimator.coveredSampleIndices(orientations[index]),
        ),
    ];
    return _buildOverlapGraph(candidates, targets);
  }

  List<_Candidate> _generateCandidates({
    required double initialHeading,
    required double roll,
  }) {
    final candidates = <_Candidate>[];
    final goldenAngle = math.pi * (3 - math.sqrt(5));

    for (var index = 0; index < candidateCount; index++) {
      final z = 1 - (2 * (index + 0.5) / candidateCount);
      final radius = math.sqrt(math.max(0, 1 - z * z));
      final theta = goldenAngle * index;
      final x = math.cos(theta) * radius;
      final y = math.sin(theta) * radius;
      final heading =
          (math.atan2(x, y) * 180 / math.pi + initialHeading + 360) % 360;
      final elevation = math.asin(z) * 180 / math.pi;
      final orientation = _orientationForDirection(
        heading: heading,
        elevation: elevation,
        roll: roll,
      );

      candidates.add(
        _Candidate(
          heading: heading,
          elevation: elevation,
          orientation: orientation,
          coverage: _estimator.coveredSampleIndices(orientation),
        ),
      );
    }

    return candidates;
  }

  double _bestOverlap(_Candidate candidate, List<_Candidate> selected) {
    var best = 0.0;
    for (final previous in selected) {
      final smaller = math.min(
        candidate.coverage.length,
        previous.coverage.length,
      );
      if (smaller == 0) continue;
      final shared = candidate.coverage.intersection(previous.coverage).length;
      best = math.max(best, shared / smaller);
    }
    return best;
  }

  SphereOverlapGraphReport _buildOverlapGraph(
    List<_Candidate> selected,
    List<SphereCaptureTarget> targets,
  ) {
    final adjacency = List.generate(selected.length, (_) => <int>{});
    final pairs = <SphereOverlapPair>[];

    for (var left = 0; left < selected.length; left++) {
      for (var right = left + 1; right < selected.length; right++) {
        final first = selected[left].coverage;
        final second = selected[right].coverage;
        final shared = first.intersection(second).length;
        final firstFraction = first.isEmpty
            ? 0.0
            : shared / first.length.toDouble();
        final secondFraction = second.isEmpty
            ? 0.0
            : shared / second.length.toDouble();
        final smaller = math.min(first.length, second.length);
        final smallerFraction = smaller == 0
            ? 0.0
            : shared / smaller.toDouble();
        final isEdge = smallerFraction >= effectiveMinimumPairOverlap;

        pairs.add(
          SphereOverlapPair(
            firstId: targets[left].id,
            secondId: targets[right].id,
            firstSampleCount: first.length,
            secondSampleCount: second.length,
            sharedSampleCount: shared,
            sharedOverFirst: firstFraction,
            sharedOverSecond: secondFraction,
            sharedOverSmaller: smallerFraction,
            isEdge: isEdge,
          ),
        );

        if (isEdge) {
          adjacency[left].add(right);
          adjacency[right].add(left);
        }
      }
    }

    final components = <List<String>>[];
    final visited = <int>{};
    for (var root = 0; root < adjacency.length; root++) {
      if (!visited.add(root)) continue;
      final component = <String>[];
      final queue = <int>[root];
      while (queue.isNotEmpty) {
        final current = queue.removeLast();
        component.add(targets[current].id);
        for (final neighbor in adjacency[current]) {
          if (visited.add(neighbor)) queue.add(neighbor);
        }
      }
      components.add(List.unmodifiable(component));
    }

    final connectedPairs = pairs.where((pair) => pair.isEdge).toList();
    final disconnectedPairs = pairs.where((pair) => !pair.isEdge).toList();
    final isolated = <String>[];
    for (var index = 0; index < adjacency.length; index++) {
      if (adjacency[index].isEmpty) isolated.add(targets[index].id);
    }

    final connectedOverlaps = connectedPairs
        .map((pair) => pair.sharedOverSmaller)
        .toList();
    final disconnectedOverlaps = disconnectedPairs
        .map((pair) => pair.sharedOverSmaller)
        .toList();

    return SphereOverlapGraphReport(
      vertexCount: selected.length,
      edgeCount: connectedPairs.length,
      connectedComponents: components.length,
      componentIds: List.unmodifiable(components),
      isolatedIds: List.unmodifiable(isolated),
      pairs: List.unmodifiable(pairs),
      averageConnectedOverlap: connectedOverlaps.isEmpty
          ? null
          : connectedOverlaps.reduce((a, b) => a + b) /
                connectedOverlaps.length,
      minimumConnectedOverlap: connectedOverlaps.isEmpty
          ? null
          : connectedOverlaps.reduce(math.min),
      maximumDisconnectedOverlap: disconnectedOverlaps.isEmpty
          ? null
          : disconnectedOverlaps.reduce(math.max),
      minimumPairOverlap: effectiveMinimumPairOverlap,
    );
  }

  static SphereOrientation _orientationForDirection({
    required double heading,
    required double elevation,
    required double roll,
  }) {
    final headingRadians = heading * math.pi / 180;
    final elevationRadians = elevation * math.pi / 180;
    final dx = math.cos(elevationRadians) * math.sin(headingRadians);
    final dy = math.cos(elevationRadians) * math.cos(headingRadians);
    final dz = math.sin(elevationRadians);

    // Base ortonormal da câmera no mundo ENU (eixo óptico = -Z local):
    // colunas da matriz de rotação R (câmera -> mundo) = [right, up, back],
    // mantendo o topo da câmera (+Y local) alinhado ao zenite (+Z mundo),
    // sem roll espúrio dependente do azimute.
    final horizNorm = math.sqrt(dx * dx + dy * dy);
    final double rx, ry, rz;
    final double ux, uy, uz;
    final double bx = -dx, by = -dy, bz = -dz;

    if (horizNorm > 1e-6) {
      // right = normalize(forward × worldUp) = normalize((dy, -dx, 0))
      rx = dy / horizNorm;
      ry = -dx / horizNorm;
      rz = 0.0;
      // up = right × forward
      ux = ry * dz - rz * dy;
      uy = rz * dx - rx * dz;
      uz = rx * dy - ry * dx;
    } else {
      // Polos (elevation ≈ ±90°): usa o limite contínuo em heading.
      final cosH = math.cos(headingRadians);
      final sinH = math.sin(headingRadians);
      rx = cosH;
      ry = -sinH;
      rz = 0.0;
      if (dz < 0) {
        // Nadir (elevation = -90°): forward = (0,0,-1), back = (0,0,+1)
        ux = sinH;
        uy = cosH;
        uz = 0.0;
      } else {
        // Zênite (elevation = +90°): forward = (0,0,+1), back = (0,0,-1)
        ux = -sinH;
        uy = -cosH;
        uz = 0.0;
      }
    }

    // Conversão estável (Shepperd) da matriz de rotação 3x3 [right, up, back]
    // para quaternion unitário wxyz.
    final m00 = rx, m01 = ux, m02 = bx;
    final m10 = ry, m11 = uy, m12 = by;
    final m20 = rz, m21 = uz, m22 = bz;
    final trace = m00 + m11 + m22;
    double qw, qx, qy, qz;
    if (trace > 0.0) {
      final s = 2.0 * math.sqrt(trace + 1.0);
      qw = 0.25 * s;
      qx = (m21 - m12) / s;
      qy = (m02 - m20) / s;
      qz = (m10 - m01) / s;
    } else if (m00 > m11 && m00 > m22) {
      final s = 2.0 * math.sqrt(1.0 + m00 - m11 - m22);
      qw = (m21 - m12) / s;
      qx = 0.25 * s;
      qy = (m01 + m10) / s;
      qz = (m02 + m20) / s;
    } else if (m11 > m22) {
      final s = 2.0 * math.sqrt(1.0 + m11 - m00 - m22);
      qw = (m02 - m20) / s;
      qx = (m01 + m10) / s;
      qy = 0.25 * s;
      qz = (m12 + m21) / s;
    } else {
      final s = 2.0 * math.sqrt(1.0 + m22 - m00 - m11);
      qw = (m10 - m01) / s;
      qx = (m02 + m20) / s;
      qy = (m12 + m21) / s;
      qz = 0.25 * s;
    }
    final norm = math.sqrt(qw * qw + qx * qx + qy * qy + qz * qz);
    qw /= norm;
    qx /= norm;
    qy /= norm;
    qz /= norm;

    final halfRoll = roll * math.pi / 360;
    final rw = math.cos(halfRoll);
    final rzRoll = -math.sin(halfRoll);

    return SphereOrientation(
      w: qw * rw - qz * rzRoll,
      x: qx * rw + qy * rzRoll,
      y: qy * rw - qx * rzRoll,
      z: qw * rzRoll + qz * rw,
      timestampNanos: 0,
    );
  }
}

class _Candidate {
  const _Candidate({
    required this.heading,
    required this.elevation,
    required this.orientation,
    required this.coverage,
  });

  final double heading;
  final double elevation;
  final SphereOrientation orientation;
  final Set<int> coverage;
}
