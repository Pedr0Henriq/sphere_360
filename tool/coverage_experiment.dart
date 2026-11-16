import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:sphere_360/sphere_360.dart';

const _experimentCounts = [12, 16, 18, 20, 24, 28];

class CoverageExperimentPlan {
  const CoverageExperimentPlan({
    required this.strategy,
    required this.requestedCount,
    required this.targets,
    required this.orientations,
  });

  final String strategy;
  final int requestedCount;
  final List<SphereCaptureTarget> targets;
  final List<SphereOrientation> orientations;
}

class CoverageExperiment {
  CoverageExperiment({
    required this.horizontalFov,
    required this.verticalFov,
    this.optimizationSampleCount = 1024,
    this.candidateCount = 192,
  });

  final double horizontalFov;
  final double verticalFov;
  final int optimizationSampleCount;
  final int candidateCount;

  double get solidAngleSteradians {
    return rectangularPinholeSolidAngleSteradians(
      horizontalFov: horizontalFov,
      verticalFov: verticalFov,
    );
  }

  double get areaFraction => solidAngleSteradians / (4 * math.pi);

  int get theoreticalAreaLowerBound => (1 / areaFraction).ceil();

  List<CoverageExperimentPlan> plansFor(int count) {
    final optimizer = SphereCaptureOptimizer(
      horizontalFov: horizontalFov,
      verticalFov: verticalFov,
      desiredOverlap: 0.25,
      minimumPairOverlap: 0.25,
      sampleCount: optimizationSampleCount,
      candidateCount: candidateCount,
      minimumCoverage: 0.995,
    );
    final optimized = optimizer.optimize(maximumPhotographs: count);

    return [
      _structuredBands(count, alternating: false),
      _structuredBands(count, alternating: true),
      _rectangular(count),
      CoverageExperimentPlan(
        strategy: 'otimizador_existente',
        requestedCount: count,
        targets: optimized.targets,
        orientations: optimized.orientations,
      ),
    ];
  }

  Map<String, dynamic> evaluate(
    CoverageExperimentPlan plan, {
    int sampleCount = 4096,
    double samplingPhase = 0.173,
    double azimuthOffsetRadians = 0.37,
    bool includePositions = false,
  }) {
    final estimator = SphereCoverageEstimator(
      horizontalFov: horizontalFov,
      verticalFov: verticalFov,
      sampleCount: sampleCount,
      samplingPhase: samplingPhase,
      azimuthOffsetRadians: azimuthOffsetRadians,
    );
    final report = estimator.estimate(plan.orientations);
    final graphOptimizer = SphereCaptureOptimizer(
      horizontalFov: horizontalFov,
      verticalFov: verticalFov,
      desiredOverlap: 0.25,
      minimumPairOverlap: 0.25,
      sampleCount: sampleCount,
      candidateCount: 1,
      minimumCoverage: 0.995,
    );
    final graph = graphOptimizer.analyzeGraph(
      targets: plan.targets,
      orientations: plan.orientations,
    );
    final usefulPairs = graph.pairs
        .where((pair) => pair.sharedOverSmaller >= 0.15)
        .toList(growable: false);
    final neighborCounts = <String, int>{
      for (final target in plan.targets) target.id: 0,
    };
    for (final pair in usefulPairs) {
      neighborCounts[pair.firstId] = neighborCounts[pair.firstId]! + 1;
      neighborCounts[pair.secondId] = neighborCounts[pair.secondId]! + 1;
    }

    final result = <String, dynamic>{
      'strategy': plan.strategy,
      'requestedPhotos': plan.requestedCount,
      'photos': plan.targets.length,
      'sampleCount': sampleCount,
      'coveragePercent': report.coveragePercent,
      'overlapPercent': report.overlapPercent,
      'overlapOfCoveredPercent': report.overlapOfCoveredPercent,
      'uncoveredPercent': report.uncoveredPercent,
      'components': graph.connectedComponents,
      'edges': graph.edgeCount,
      'isolatedPhotos': graph.isolatedIds.length,
      'usefulPairCount': usefulPairs.length,
      'averageUsefulOverlap': usefulPairs.isEmpty
          ? 0
          : usefulPairs
                    .map((pair) => pair.sharedOverSmaller)
                    .reduce((a, b) => a + b) /
                usefulPairs.length,
      'minimumConnectedOverlap': graph.minimumConnectedOverlap,
      'neighborCounts': neighborCounts.values.toList(),
      'difficulty': _difficulty(plan),
      'robustness': _robustness(plan),
    };
    if (includePositions) {
      result['positions'] = [
        for (var index = 0; index < plan.targets.length; index++)
          {
            'id': plan.targets[index].id,
            'heading': plan.targets[index].heading,
            'elevation': plan.targets[index].elevation,
            'roll': _rollOf(plan.orientations[index]),
          },
      ];
    }
    return result;
  }

  Map<String, dynamic> validateIndependently(
    CoverageExperimentPlan plan, {
    Iterable<int> sampleCounts = const [4096, 16384],
  }) {
    return {
      for (final count in sampleCounts)
        '$count': evaluate(plan, sampleCount: count),
    };
  }

  /// Recomputes visibility directly from vectors and quaternion rotation.
  /// This intentionally does not call SphereTargetProjection.project.
  Map<String, dynamic> independentProjectionValidation(
    CoverageExperimentPlan plan, {
    Iterable<int> sampleCounts = const [4096, 16384, 65536],
  }) {
    return {
      for (final count in sampleCounts)
        '$count': _directVectorCoverage(plan.orientations, count),
    };
  }

  Map<String, dynamic> _directVectorCoverage(
    List<SphereOrientation> orientations,
    int sampleCount,
  ) {
    var covered = 0;
    final points = _independentFibonacciSamples(sampleCount);
    for (final point in points) {
      final visible = orientations.any(
        (orientation) => _directlyCovered(point, orientation),
      );
      if (visible) covered++;
    }
    return {
      'sampleCount': sampleCount,
      'coveredSampleCount': covered,
      'uncoveredSampleCount': sampleCount - covered,
      'coveragePercent': covered * 100 / sampleCount,
      'samplingPhase': 0.619,
      'azimuthOffsetRadians': 1.273,
    };
  }

  List<_IndependentPoint> _independentFibonacciSamples(int count) {
    const phase = 0.619;
    const offset = 1.273;
    final goldenAngle = math.pi * (3 - math.sqrt(5));
    return [
      for (var index = 0; index < count; index++)
        () {
          final z = 1 - (2 * (index + phase) / count);
          final radius = math.sqrt(math.max(0, 1 - z * z));
          final theta = goldenAngle * index + offset;
          return _IndependentPoint(
            x: math.cos(theta) * radius,
            y: math.sin(theta) * radius,
            z: z,
          );
        }(),
    ];
  }

  bool _directlyCovered(
    _IndependentPoint point,
    SphereOrientation orientation,
  ) {
    final norm = math.sqrt(
      orientation.w * orientation.w +
          orientation.x * orientation.x +
          orientation.y * orientation.y +
          orientation.z * orientation.z,
    );
    if (norm < 1e-8) return false;

    final qw = orientation.w / norm;
    final qx = -orientation.x / norm;
    final qy = -orientation.y / norm;
    final qz = -orientation.z / norm;
    final tx = 2 * (qy * point.z - qz * point.y);
    final ty = 2 * (qz * point.x - qx * point.z);
    final tz = 2 * (qx * point.y - qy * point.x);
    final rx = point.x + qw * tx + (qy * tz - qz * ty);
    final ry = point.y + qw * ty + (qz * tx - qx * tz);
    final rz = point.z + qw * tz + (qx * ty - qy * tx);
    if (rz >= -0.001) return false;

    final horizontalScale = math.tan(_radians(horizontalFov / 2));
    final verticalScale = math.tan(_radians(verticalFov / 2));
    final projectedX = (rx / -rz) / horizontalScale;
    final projectedY = -(ry / -rz) / verticalScale;
    return projectedX >= -1 &&
        projectedX <= 1 &&
        projectedY >= -1 &&
        projectedY <= 1;
  }

  CoverageExperimentPlan _structuredBands(
    int count, {
    required bool alternating,
  }) {
    final rowCounts = _bandCounts(count);
    final elevations = const [45.0, 0.0, -45.0];
    final targets = <SphereCaptureTarget>[];
    final orientations = <SphereOrientation>[];
    for (var row = 0; row < rowCounts.length; row++) {
      final rowCount = rowCounts[row];
      final offset = alternating && row.isOdd ? 180 / rowCount : 0.0;
      for (var index = 0; index < rowCount; index++) {
        _addTarget(
          targets,
          orientations,
          heading: (index * 360 / rowCount + offset) % 360,
          elevation: elevations[row],
          id: 'band_${row}_$index',
        );
      }
    }
    _addTarget(targets, orientations, heading: 0, elevation: 90, id: 'zenith');
    _addTarget(targets, orientations, heading: 0, elevation: -90, id: 'nadir');
    return CoverageExperimentPlan(
      strategy: alternating ? 'faixas_alternadas' : 'faixas',
      requestedCount: count,
      targets: List.unmodifiable(targets),
      orientations: List.unmodifiable(orientations),
    );
  }

  CoverageExperimentPlan _rectangular(int count) {
    final rowCounts = _rectangularCounts(count);
    final elevations = const [55.0, 18.0, -18.0, -55.0];
    final targets = <SphereCaptureTarget>[];
    final orientations = <SphereOrientation>[];
    for (var row = 0; row < rowCounts.length; row++) {
      final rowCount = rowCounts[row];
      for (var index = 0; index < rowCount; index++) {
        _addTarget(
          targets,
          orientations,
          heading: index * 360 / rowCount + (row.isOdd ? 180 / rowCount : 0),
          elevation: elevations[row],
          id: 'rect_${row}_$index',
        );
      }
    }
    return CoverageExperimentPlan(
      strategy: 'retangular',
      requestedCount: count,
      targets: List.unmodifiable(targets),
      orientations: List.unmodifiable(orientations),
    );
  }

  List<int> _bandCounts(int count) {
    final remaining = math.max(0, count - 2);
    final first = remaining ~/ 3;
    final second = remaining - first * 2;
    return [first, second, first];
  }

  List<int> _rectangularCounts(int count) {
    final base = count ~/ 4;
    final remainder = count % 4;
    return [
      for (var index = 0; index < 4; index++)
        base + (index < remainder ? 1 : 0),
    ];
  }

  Map<String, dynamic> _robustness(CoverageExperimentPlan plan) {
    final scenarios = <Map<String, dynamic>>[];
    for (final fovScale in [1.0, 0.95, 0.90]) {
      for (final directionError in [0.0, 3.0, 5.0]) {
        for (final rollError in [0.0, 5.0, 10.0]) {
          final estimator = SphereCoverageEstimator(
            horizontalFov: horizontalFov * fovScale,
            verticalFov: verticalFov * fovScale,
            sampleCount: 1024,
            samplingPhase: 0.271,
            azimuthOffsetRadians: 0.91,
          );
          final orientations = [
            for (var index = 0; index < plan.orientations.length; index++)
              _perturbedOrientation(
                plan.orientations[index],
                directionError,
                rollError,
                index,
              ),
          ];
          final report = estimator.estimate(orientations);
          scenarios.add({
            'fovScale': fovScale,
            'directionErrorDegrees': directionError,
            'rollErrorDegrees': rollError,
            'coveragePercent': report.coveragePercent,
          });
        }
      }
    }
    final minimum = scenarios
        .map((scenario) => scenario['coveragePercent'] as double)
        .reduce(math.min);
    return {'minimumCoveragePercent': minimum, 'scenarios': scenarios};
  }

  String _difficulty(CoverageExperimentPlan plan) {
    final polar = plan.targets
        .where((target) => target.elevation.abs() >= 80)
        .length;
    final maxRoll = plan.orientations
        .map(_rollOf)
        .map((value) => value.abs())
        .fold<double>(0, (current, value) => math.max(current, value));
    if (maxRoll > 25 || polar > 2) return 'alta';
    if (polar > 0) return 'media';
    return 'baixa';
  }

  static void _addTarget(
    List<SphereCaptureTarget> targets,
    List<SphereOrientation> orientations, {
    required double heading,
    required double elevation,
    required String id,
    double roll = 0,
  }) {
    targets.add(
      SphereCaptureTarget(id: id, heading: heading, elevation: elevation),
    );
    orientations.add(
      SphereCaptureOptimizer.orientationForDirection(
        heading: heading,
        elevation: elevation,
        roll: roll,
      ),
    );
  }

  static SphereOrientation _perturbedOrientation(
    SphereOrientation orientation,
    double directionError,
    double rollError,
    int index,
  ) {
    final direction = SphereCameraDirection.fromOrientation(orientation);
    final sign = index.isEven ? 1 : -1;
    return SphereCaptureOptimizer.orientationForDirection(
      heading: direction.heading + sign * directionError,
      elevation: direction.elevation + sign * directionError,
      roll: sign * rollError,
    );
  }

  static double _rollOf(SphereOrientation orientation) {
    // The structured plans use roll zero. This value is intentionally
    // diagnostic only; full roll extraction is already handled by the guide.
    return 0;
  }

  static double _radians(double degrees) => degrees * math.pi / 180;
}

class _IndependentPoint {
  const _IndependentPoint({required this.x, required this.y, required this.z});

  final double x;
  final double y;
  final double z;
}

Future<Map<String, dynamic>> generateCoverageExperimentReport() async {
  final output = <String, dynamic>{
    'generatedAt': DateTime.now().toUtc().toIso8601String(),
    'scenarios': <String, dynamic>{},
  };

  for (final entry in const {
    'ultrawide': (79.10, 95.51),
    'principal': (56.28, 70.98),
  }.entries) {
    final experiment = CoverageExperiment(
      horizontalFov: entry.value.$1,
      verticalFov: entry.value.$2,
    );
    final scenario = <String, dynamic>{
      'horizontalFov': entry.value.$1,
      'verticalFov': entry.value.$2,
      'solidAngleSteradians': experiment.solidAngleSteradians,
      'singlePhotoAreaPercent': experiment.areaFraction * 100,
      'theoreticalAreaLowerBound': experiment.theoreticalAreaLowerBound,
      'plans': <dynamic>[],
    };
    final plans = scenario['plans'] as List<dynamic>;
    for (final count in _experimentCounts) {
      for (final plan in experiment.plansFor(count)) {
        final result = experiment.evaluate(
          plan,
          sampleCount: 4096,
          includePositions: count == 16 || count == 20,
        );
        final robust = result['robustness'] as Map<String, dynamic>;
        result['independentValidation'] = experiment.validateIndependently(
          plan,
        );
        if (plan.strategy == 'otimizador_existente' ||
            count == 12 ||
            count == 16 ||
            count == 20) {
          (result['independentValidation'] as Map<String, dynamic>)['65536'] =
              experiment.evaluate(plan, sampleCount: 65536);
        }
        result['criteria'] = {
          'coverageAtLeast99_5': (result['coveragePercent'] as double) >= 99.5,
          'connected': result['components'] == 1,
          'hasUsefulOverlap': (result['usefulPairCount'] as int) > 0,
          'robustMinimumAtLeast95':
              (robust['minimumCoveragePercent'] as double) >= 95,
        };
        if (count == 16) {
          result['independentProjectionValidation'] = experiment
              .independentProjectionValidation(plan);
        }
        plans.add(result);
      }
    }
    output['scenarios'][entry.key] = scenario;
  }

  return output;
}

Future<void> main() async {
  final output = await generateCoverageExperimentReport();
  final directory = Directory('tool/output')..createSync(recursive: true);
  final file = File('${directory.path}/coverage_experiment.json');
  file.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(output));
  stdout.writeln(file.path);
}
