import 'dart:math' as math;

import '../../orientation/sphere_orientation.dart';

class CameraGeometry {
  const CameraGeometry({
    required this.horizontalFovDegrees,
    required this.verticalFovDegrees,
  }) : assert(horizontalFovDegrees > 0 && horizontalFovDegrees < 180),
       assert(verticalFovDegrees > 0 && verticalFovDegrees < 180);

  final double horizontalFovDegrees;
  final double verticalFovDegrees;

  double get horizontalHalfTangent =>
      math.tan(horizontalFovDegrees * math.pi / 360);

  double get verticalHalfTangent =>
      math.tan(verticalFovDegrees * math.pi / 360);

  /// Ajusta o FOV quando a câmera entrega um stream/JPEG com proporção diferente
  /// do sensor físico (ex.: sensor 4:3 capturado em 16:9 pelo CameraX).
  CameraGeometry croppedToAspect(double captureAspect) {
    if (!captureAspect.isFinite || captureAspect <= 0) return this;
    final sensorAspect = horizontalHalfTangent / verticalHalfTangent;
    if ((captureAspect - sensorAspect).abs() <= 0.01) return this;
    if (captureAspect < sensorAspect) {
      final croppedHalfTanH = verticalHalfTangent * captureAspect;
      final croppedFovH = 2 * math.atan(croppedHalfTanH) * 180 / math.pi;
      return CameraGeometry(
        horizontalFovDegrees: croppedFovH,
        verticalFovDegrees: verticalFovDegrees,
      );
    }
    final croppedHalfTanV = horizontalHalfTangent / captureAspect;
    final croppedFovV = 2 * math.atan(croppedHalfTanV) * 180 / math.pi;
    return CameraGeometry(
      horizontalFovDegrees: horizontalFovDegrees,
      verticalFovDegrees: croppedFovV,
    );
  }

  /// O plugin usa o eixo óptico traseiro local -Z.
  bool containsLocalDirection(SphericalDirection direction) {
    if (direction.z >= -1e-9) return false;
    final normalizedX = direction.x / -direction.z;
    final normalizedY = direction.y / -direction.z;
    return normalizedX.abs() <= horizontalHalfTangent &&
        normalizedY.abs() <= verticalHalfTangent;
  }

  bool containsGlobalDirection(
    SphericalDirection direction,
    SphereOrientation cameraOrientation,
  ) {
    return containsLocalDirection(
      _rotateByQuaternion(
        direction,
        _conjugate(_normalize(cameraOrientation)),
      ),
    );
  }
}

class SphericalDirection {
  const SphericalDirection(this.x, this.y, this.z);

  final double x;
  final double y;
  final double z;

  factory SphericalDirection.fromHeadingElevation({
    required double headingDegrees,
    required double elevationDegrees,
  }) {
    final heading = headingDegrees * math.pi / 180;
    final elevation = elevationDegrees * math.pi / 180;
    final cosElevation = math.cos(elevation);
    return SphericalDirection(
      cosElevation * math.sin(heading),
      cosElevation * math.cos(heading),
      math.sin(elevation),
    );
  }

  double get length => math.sqrt(x * x + y * y + z * z);
}

class SphericalSamplingConfig {
  const SphericalSamplingConfig({
    this.sampleCount = 4096,
    this.phase = 0.5,
    this.azimuthOffsetRadians = 0,
  });

  final int sampleCount;
  final double phase;
  final double azimuthOffsetRadians;
}

class SphericalSampleSet {
  SphericalSampleSet(this.directions);

  final List<SphericalDirection> directions;

  factory SphericalSampleSet.fibonacci(SphericalSamplingConfig config) {
    if (config.sampleCount <= 0) {
      throw ArgumentError.value(config.sampleCount, 'sampleCount');
    }
    if (config.phase < 0 || config.phase >= 1) {
      throw ArgumentError.value(config.phase, 'phase');
    }
    final points = <SphericalDirection>[];
    final goldenAngle = math.pi * (3 - math.sqrt(5));
    for (var index = 0; index < config.sampleCount; index++) {
      final z = 1 - 2 * (index + config.phase) / config.sampleCount;
      final radius = math.sqrt(math.max(0, 1 - z * z));
      final theta = goldenAngle * index + config.azimuthOffsetRadians;
      points.add(
        SphericalDirection(
          math.cos(theta) * radius,
          math.sin(theta) * radius,
          z,
        ),
      );
    }
    return SphericalSampleSet(List.unmodifiable(points));
  }
}

class SphericalCoverageResult {
  const SphericalCoverageResult({
    required this.sampleCount,
    required this.coveredSampleCount,
    required this.overlapSampleCount,
    required this.uncoveredSampleCount,
    required this.observationDistribution,
    required this.coverageMask,
  });

  final int sampleCount;
  final int coveredSampleCount;
  final int overlapSampleCount;
  final int uncoveredSampleCount;
  final Map<int, int> observationDistribution;
  final List<int> coverageMask;

  double get coveragePercent =>
      sampleCount == 0 ? 0 : coveredSampleCount * 100 / sampleCount;
  double get overlapCoveragePercent =>
      sampleCount == 0 ? 0 : overlapSampleCount * 100 / sampleCount;
  double get uncoveredPercent =>
      sampleCount == 0 ? 100 : uncoveredSampleCount * 100 / sampleCount;
}

class SphericalCoverageValidator {
  SphericalCoverageValidator({
    required this.geometry,
    SphericalSamplingConfig sampling = const SphericalSamplingConfig(),
  }) : samples = SphericalSampleSet.fibonacci(sampling);

  final CameraGeometry geometry;
  final SphericalSampleSet samples;

  SphericalCoverageResult validate(
    List<SphereOrientation> orientations, {
    double orientationPerturbationDegrees = 0,
    double rollPerturbationDegrees = 0,
  }) {
    final scenarios = _perturbationScenarios(
      orientationPerturbationDegrees,
      rollPerturbationDegrees,
    );
    SphericalCoverageResult? worst;
    for (final scenario in scenarios) {
      final perturbed = [
        for (final orientation in orientations)
          _applyPerturbation(orientation, scenario),
      ];
      final result = _validateNominal(perturbed);
      if (worst == null || _isWorse(result, worst)) worst = result;
    }
    return worst ?? _validateNominal(const []);
  }

  List<int> coverageMaskFor(SphereOrientation orientation) {
    final norm = math.sqrt(
      orientation.w * orientation.w +
          orientation.x * orientation.x +
          orientation.y * orientation.y +
          orientation.z * orientation.z,
    );
    if (norm < 1e-12) throw StateError('Quaternion inválido.');
    // Conjugado normalizado (mundo -> câmera) convertido em matriz 3x3 uma vez.
    final qw = orientation.w / norm;
    final qx = -orientation.x / norm;
    final qy = -orientation.y / norm;
    final qz = -orientation.z / norm;

    final r00 = 1 - 2 * (qy * qy + qz * qz);
    final r01 = 2 * (qx * qy - qw * qz);
    final r02 = 2 * (qx * qz + qw * qy);
    final r10 = 2 * (qx * qy + qw * qz);
    final r11 = 1 - 2 * (qx * qx + qz * qz);
    final r12 = 2 * (qy * qz - qw * qx);
    final r20 = 2 * (qx * qz - qw * qy);
    final r21 = 2 * (qy * qz + qw * qx);
    final r22 = 1 - 2 * (qx * qx + qy * qy);

    final tanH = geometry.horizontalHalfTangent;
    final tanV = geometry.verticalHalfTangent;
    final dirs = samples.directions;
    final mask = <int>[];

    for (var index = 0; index < dirs.length; index++) {
      final d = dirs[index];
      final lz = r20 * d.x + r21 * d.y + r22 * d.z;
      if (lz >= -1e-9) continue;
      final invDepth = -1.0 / lz;
      final lx = (r00 * d.x + r01 * d.y + r02 * d.z) * invDepth;
      if (lx.abs() > tanH) continue;
      final ly = (r10 * d.x + r11 * d.y + r12 * d.z) * invDepth;
      if (ly.abs() <= tanV) {
        mask.add(index);
      }
    }
    return mask;
  }

  SphericalCoverageResult _validateNominal(
    List<SphereOrientation> orientations,
  ) {
    final counts = List<int>.filled(samples.directions.length, 0);
    for (final orientation in orientations) {
      for (final index in coverageMaskFor(orientation)) {
        counts[index]++;
      }
    }
    final distribution = <int, int>{};
    var covered = 0;
    var overlap = 0;
    for (final count in counts) {
      distribution[count] = (distribution[count] ?? 0) + 1;
      if (count > 0) covered++;
      if (count >= 2) overlap++;
    }
    return SphericalCoverageResult(
      sampleCount: counts.length,
      coveredSampleCount: covered,
      overlapSampleCount: overlap,
      uncoveredSampleCount: counts.length - covered,
      observationDistribution: Map.unmodifiable(distribution),
      coverageMask: List.unmodifiable(counts),
    );
  }

  bool _isWorse(SphericalCoverageResult candidate, SphericalCoverageResult current) {
    if (candidate.coveredSampleCount != current.coveredSampleCount) {
      return candidate.coveredSampleCount < current.coveredSampleCount;
    }
    return candidate.overlapSampleCount < current.overlapSampleCount;
  }

  static List<_Perturbation> _perturbationScenarios(double orientation, double roll) {
    if (orientation <= 0 && roll <= 0) return const [_Perturbation.zero()];
    return [
      const _Perturbation.zero(),
      _Perturbation(yaw: orientation),
      _Perturbation(yaw: -orientation),
      _Perturbation(pitch: orientation),
      _Perturbation(pitch: -orientation),
      _Perturbation(roll: roll),
      _Perturbation(roll: -roll),
    ];
  }

  static SphereOrientation _applyPerturbation(
    SphereOrientation orientation,
    _Perturbation perturbation,
  ) {
    var result = _normalize(orientation);
    if (perturbation.yaw != 0) {
      result = _multiply(_axisAngle(0, 0, 1, perturbation.yaw), result);
    }
    if (perturbation.pitch != 0) {
      result = _multiply(_axisAngle(1, 0, 0, perturbation.pitch), result);
    }
    if (perturbation.roll != 0) {
      result = _multiply(result, _axisAngle(0, 0, 1, perturbation.roll));
    }
    return result;
  }
}

class _Perturbation {
  const _Perturbation({this.yaw = 0, this.pitch = 0, this.roll = 0});
  const _Perturbation.zero() : this();
  final double yaw;
  final double pitch;
  final double roll;
}

SphereOrientation _normalize(SphereOrientation value) {
  final norm = math.sqrt(value.w * value.w + value.x * value.x + value.y * value.y + value.z * value.z);
  if (norm < 1e-12) throw StateError('Quaternion inválido.');
  return SphereOrientation(w: value.w / norm, x: value.x / norm, y: value.y / norm, z: value.z / norm, timestampNanos: value.timestampNanos);
}

SphereOrientation _conjugate(SphereOrientation value) => SphereOrientation(w: value.w, x: -value.x, y: -value.y, z: -value.z, timestampNanos: value.timestampNanos);

SphereOrientation _multiply(SphereOrientation a, SphereOrientation b) => SphereOrientation(
  w: a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
  x: a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
  y: a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
  z: a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w,
  timestampNanos: b.timestampNanos,
);

SphereOrientation _axisAngle(double x, double y, double z, double degrees) {
  final radians = degrees * math.pi / 360;
  final sine = math.sin(radians);
  return SphereOrientation(w: math.cos(radians), x: x * sine, y: y * sine, z: z * sine, timestampNanos: 0);
}

SphericalDirection _rotateByQuaternion(
  SphericalDirection vector,
  SphereOrientation quaternion,
) {
  final q = _normalize(quaternion);
  final tx = 2 * (q.y * vector.z - q.z * vector.y);
  final ty = 2 * (q.z * vector.x - q.x * vector.z);
  final tz = 2 * (q.x * vector.y - q.y * vector.x);
  return SphericalDirection(
    vector.x + q.w * tx + q.y * tz - q.z * ty,
    vector.y + q.w * ty + q.z * tx - q.x * tz,
    vector.z + q.w * tz + q.x * ty - q.y * tx,
  );
}
