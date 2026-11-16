import 'dart:math' as math;

import '../../orientation/sphere_orientation.dart';
import '../guidance/sphere_capture_guide.dart';

class SphereCoveragePoint {
  const SphereCoveragePoint({
    required this.index,
    required this.x,
    required this.y,
    required this.z,
    required this.heading,
    required this.elevation,
  });

  final int index;
  final double x;
  final double y;
  final double z;
  final double heading;
  final double elevation;
}

class SphereCoverageReport {
  const SphereCoverageReport({
    required this.sampleCount,
    required this.orientationCount,
    required this.coveredSampleCount,
    required this.overlapSampleCount,
    required this.uncoveredSampleCount,
    required this.observationDistribution,
    required this.uncoveredRegions,
  });

  final int sampleCount;
  final int orientationCount;
  final int coveredSampleCount;
  final int overlapSampleCount;
  final int uncoveredSampleCount;
  final Map<int, int> observationDistribution;
  final List<SphereCoveragePoint> uncoveredRegions;

  double get coverageFraction =>
      sampleCount == 0 ? 0 : coveredSampleCount / sampleCount;

  double get overlapFraction =>
      sampleCount == 0 ? 0 : overlapSampleCount / sampleCount;

  /// Overlap measured only inside the part of the sphere that is covered.
  double get overlapOfCoveredFraction =>
      coveredSampleCount == 0 ? 0 : overlapSampleCount / coveredSampleCount;

  double get uncoveredFraction =>
      sampleCount == 0 ? 1 : uncoveredSampleCount / sampleCount;

  double get coveragePercent => coverageFraction * 100;
  double get overlapPercent => overlapFraction * 100;
  double get overlapOfCoveredPercent => overlapOfCoveredFraction * 100;
  double get uncoveredPercent => uncoveredFraction * 100;
}

/// Solid angle of a rectangular pinhole camera.
///
/// FOV values are expressed in degrees. The formula uses the exact spherical
/// rectangle expression rather than multiplying the two angular spans.
double rectangularPinholeSolidAngleSteradians({
  required double horizontalFov,
  required double verticalFov,
}) {
  if (horizontalFov <= 0 || horizontalFov >= 180) {
    throw ArgumentError.value(horizontalFov, 'horizontalFov');
  }
  if (verticalFov <= 0 || verticalFov >= 180) {
    throw ArgumentError.value(verticalFov, 'verticalFov');
  }

  final horizontal = horizontalFov * math.pi / 360;
  final vertical = verticalFov * math.pi / 360;
  return 4 * math.asin(math.sin(horizontal) * math.sin(vertical));
}

/// Estimates spherical coverage using equal-area Fibonacci samples.
///
/// The model is a rectangular pinhole camera. FOV values are supplied by the
/// caller and are not inferred from the physical sensor. A sample is covered
/// only when it is in front of the camera and its full-angle projection falls
/// inside both FOV limits. The existing quaternion projection is reused, so
/// roll remains part of the calculation.
class SphereCoverageEstimator {
  SphereCoverageEstimator({
    required this.horizontalFov,
    required this.verticalFov,
    this.sampleCount = 2048,
    this.samplingPhase = 0.5,
    this.azimuthOffsetRadians = 0,
  }) : samples = _fibonacciSamples(
         sampleCount,
         samplingPhase: samplingPhase,
         azimuthOffsetRadians: azimuthOffsetRadians,
       ) {
    _validateFov(horizontalFov, 'horizontalFov');
    _validateFov(verticalFov, 'verticalFov');
    if (sampleCount <= 0) {
      throw ArgumentError.value(sampleCount, 'sampleCount');
    }
    if (samplingPhase < 0 || samplingPhase >= 1 || samplingPhase.isNaN) {
      throw ArgumentError.value(samplingPhase, 'samplingPhase');
    }
  }

  final double horizontalFov;
  final double verticalFov;
  final int sampleCount;
  final double samplingPhase;
  final double azimuthOffsetRadians;
  final List<SphereCoveragePoint> samples;

  SphereCoverageReport estimate(Iterable<SphereOrientation> orientations) {
    final counts = List<int>.filled(sampleCount, 0);
    var orientationCount = 0;

    for (final orientation in orientations) {
      orientationCount++;
      for (final sample in samples) {
        if (_isCovered(sample, orientation)) {
          counts[sample.index]++;
        }
      }
    }

    final distribution = <int, int>{};
    var covered = 0;
    var overlap = 0;
    final uncovered = <SphereCoveragePoint>[];

    for (var index = 0; index < counts.length; index++) {
      final observations = counts[index];
      distribution[observations] = (distribution[observations] ?? 0) + 1;

      if (observations > 0) {
        covered++;
      } else {
        uncovered.add(samples[index]);
      }

      if (observations >= 2) {
        overlap++;
      }
    }

    return SphereCoverageReport(
      sampleCount: sampleCount,
      orientationCount: orientationCount,
      coveredSampleCount: covered,
      overlapSampleCount: overlap,
      uncoveredSampleCount: uncovered.length,
      observationDistribution: Map.unmodifiable(distribution),
      uncoveredRegions: List.unmodifiable(uncovered),
    );
  }

  Set<int> coveredSampleIndices(SphereOrientation orientation) {
    final covered = <int>{};
    for (final sample in samples) {
      if (_isCovered(sample, orientation)) {
        covered.add(sample.index);
      }
    }
    return covered;
  }

  bool _isCovered(SphereCoveragePoint sample, SphereOrientation orientation) {
    final target = SphereCaptureTarget(
      id: 'coverage_${sample.index}',
      heading: sample.heading,
      elevation: sample.elevation,
    );
    final projection = SphereTargetProjection.project(
      target: target,
      orientation: orientation,
      horizontalFov: horizontalFov,
      verticalFov: verticalFov,
    );

    return projection != null &&
        projection.x >= -1.0 &&
        projection.x <= 1.0 &&
        projection.y >= -1.0 &&
        projection.y <= 1.0;
  }

  static List<SphereCoveragePoint> _fibonacciSamples(
    int count, {
    required double samplingPhase,
    required double azimuthOffsetRadians,
  }) {
    if (count <= 0) return const [];

    final points = <SphereCoveragePoint>[];
    final goldenAngle = math.pi * (3 - math.sqrt(5));

    for (var index = 0; index < count; index++) {
      final z = 1 - (2 * (index + samplingPhase) / count);
      final radius = math.sqrt(math.max(0, 1 - z * z));
      final theta = goldenAngle * index + azimuthOffsetRadians;
      final x = math.cos(theta) * radius;
      final y = math.sin(theta) * radius;

      final elevation = math.asin(z) * 180 / math.pi;
      final heading = (math.atan2(x, y) * 180 / math.pi + 360) % 360;

      points.add(
        SphereCoveragePoint(
          index: index,
          x: x,
          y: y,
          z: z,
          heading: heading,
          elevation: elevation,
        ),
      );
    }

    return List.unmodifiable(points);
  }

  static void _validateFov(double value, String name) {
    if (value <= 0 || value >= 180 || value.isNaN) {
      throw ArgumentError.value(value, name, 'deve estar entre 0 e 180 graus');
    }
  }
}
