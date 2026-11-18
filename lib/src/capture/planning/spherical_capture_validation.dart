import 'dart:math' as math;

import '../../orientation/sphere_orientation.dart';
import '../guidance/sphere_capture_guide.dart';
import 'camera_geometry.dart';
import 'spherical_capture_planner.dart';

class IndependentPerturbationConfig {
  const IndependentPerturbationConfig({
    this.simulationCount = 100,
    this.sampleCount = 2048,
    this.directionErrorDegrees = 3,
    this.rollErrorDegrees = 0,
    this.seed = 0x5EED360,
  });

  final int simulationCount;
  final int sampleCount;
  final double directionErrorDegrees;
  final double rollErrorDegrees;
  final int seed;
}

class IndependentPerturbationReport {
  const IndependentPerturbationReport({
    required this.simulationCount,
    required this.sampleCount,
    required this.meanCoveragePercent,
    required this.worstCoveragePercent,
    required this.meanOverlapPercent,
    required this.minimumOverlapPercent,
    required this.simulationsWithGaps,
    required this.maximumUncoveredSamples,
    required this.seed,
  });

  final int simulationCount;
  final int sampleCount;
  final double meanCoveragePercent;
  final double worstCoveragePercent;
  final double meanOverlapPercent;
  final double minimumOverlapPercent;
  final int simulationsWithGaps;
  final int maximumUncoveredSamples;
  final int seed;

  double get gapSimulationPercent =>
      simulationCount == 0 ? 0 : simulationsWithGaps * 100 / simulationCount;
}

/// Avalia erros independentes por fotografia.
///
/// A perturbação direcional é criada em torno de um eixo perpendicular ao
/// eixo óptico, portanto sua magnitude não excede [directionErrorDegrees].
/// O roll é aplicado separadamente no eixo local da câmera. Os resultados são
/// estatísticos e não constituem uma prova para todas as perturbações.
class SphericalIndependentRobustnessEvaluator {
  const SphericalIndependentRobustnessEvaluator({required this.geometry});

  final CameraGeometry geometry;

  IndependentPerturbationReport evaluate({
    required List<SphereOrientation> orientations,
    IndependentPerturbationConfig config = const IndependentPerturbationConfig(),
    double minimumPairOverlap = 0.25,
  }) {
    if (config.simulationCount <= 0 || config.sampleCount <= 0) {
      throw ArgumentError('simulationCount e sampleCount devem ser positivos');
    }
    final validator = SphericalCoverageValidator(
      geometry: geometry,
      sampling: SphericalSamplingConfig(sampleCount: config.sampleCount),
    );
    final random = _DeterministicRandom(config.seed);
    var coverageSum = 0.0;
    var overlapSum = 0.0;
    var worstCoverage = double.infinity;
    var minimumOverlap = double.infinity;
    var simulationsWithGaps = 0;
    var maximumUncovered = 0;

    for (var simulation = 0; simulation < config.simulationCount; simulation++) {
      final perturbed = [
        for (final orientation in orientations)
          _perturb(
            orientation,
            random,
            config.directionErrorDegrees,
            config.rollErrorDegrees,
          ),
      ];
      final result = validator.validate(perturbed);
      final overlap = CaptureOverlapAnalyzer(validator: validator).analyze(
        targets: [
          for (var index = 0; index < perturbed.length; index++)
            SphereCaptureTarget(
              id: 'frame_$index',
              heading: 0,
              elevation: 0,
            ),
        ],
        orientations: perturbed,
        minimumPairOverlap: minimumPairOverlap,
      );
      final overlapPercent = result.overlapCoveragePercent;
      coverageSum += result.coveragePercent;
      overlapSum += overlapPercent;
      worstCoverage = math.min(worstCoverage, result.coveragePercent);
      minimumOverlap = math.min(
        minimumOverlap,
        overlap.minimumEdgeOverlap == null
            ? 0
            : overlap.minimumEdgeOverlap! * 100,
      );
      if (result.uncoveredSampleCount > 0) simulationsWithGaps++;
      maximumUncovered = math.max(maximumUncovered, result.uncoveredSampleCount);
    }

    return IndependentPerturbationReport(
      simulationCount: config.simulationCount,
      sampleCount: config.sampleCount,
      meanCoveragePercent: coverageSum / config.simulationCount,
      worstCoveragePercent: worstCoverage,
      meanOverlapPercent: overlapSum / config.simulationCount,
      minimumOverlapPercent: minimumOverlap == double.infinity ? 0 : minimumOverlap,
      simulationsWithGaps: simulationsWithGaps,
      maximumUncoveredSamples: maximumUncovered,
      seed: config.seed,
    );
  }

  static SphereOrientation _perturb(
    SphereOrientation orientation,
    _DeterministicRandom random,
    double directionLimit,
    double rollLimit,
  ) {
    final normalized = _normalize(orientation);
    final optical = _rotate(normalized, const SphericalDirection(0, 0, -1));
    var axis = SphericalDirection(
      random.nextSigned(),
      random.nextSigned(),
      random.nextSigned(),
    );
    axis = _subtract(axis, _scale(optical, _dot(axis, optical)));
    axis = _normalizeDirection(axis);
    final angle = random.nextDouble() * directionLimit;
    var result = _multiply(
      _axisAngle(axis, angle),
      normalized,
    );
    if (rollLimit > 0) {
      result = _multiply(
        result,
        _axisAngle(const SphericalDirection(0, 0, 1),
            random.nextSigned() * random.nextDouble() * rollLimit),
      );
    }
    return result;
  }
}

class _DeterministicRandom {
  _DeterministicRandom(this._state);
  int _state;

  double nextDouble() {
    _state = (1664525 * _state + 1013904223) & 0x7fffffff;
    return _state / 0x80000000;
  }

  double nextSigned() => nextDouble() * 2 - 1;
}

double _dot(SphericalDirection a, SphericalDirection b) =>
    a.x * b.x + a.y * b.y + a.z * b.z;

SphericalDirection _subtract(SphericalDirection a, SphericalDirection b) =>
    SphericalDirection(a.x - b.x, a.y - b.y, a.z - b.z);

SphericalDirection _scale(SphericalDirection a, double factor) =>
    SphericalDirection(a.x * factor, a.y * factor, a.z * factor);

SphericalDirection _normalizeDirection(SphericalDirection value) {
  final length = value.length;
  if (length < 1e-12) return const SphericalDirection(1, 0, 0);
  return _scale(value, 1 / length);
}

SphereOrientation _normalize(SphereOrientation value) {
  final norm = math.sqrt(value.w * value.w + value.x * value.x + value.y * value.y + value.z * value.z);
  if (norm < 1e-12) throw StateError('Quaternion inválido.');
  return SphereOrientation(w: value.w / norm, x: value.x / norm, y: value.y / norm, z: value.z / norm, timestampNanos: value.timestampNanos);
}

SphereOrientation _multiply(SphereOrientation a, SphereOrientation b) => SphereOrientation(
  w: a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
  x: a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
  y: a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
  z: a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w,
  timestampNanos: b.timestampNanos,
);

SphereOrientation _axisAngle(SphericalDirection axis, double degrees) {
  final radians = degrees * math.pi / 360;
  final sine = math.sin(radians);
  return SphereOrientation(w: math.cos(radians), x: axis.x * sine, y: axis.y * sine, z: axis.z * sine, timestampNanos: 0);
}

SphericalDirection _rotate(SphereOrientation quaternion, SphericalDirection vector) {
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
