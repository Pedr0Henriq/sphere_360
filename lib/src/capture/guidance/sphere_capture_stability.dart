import 'dart:math' as math;

import '../../orientation/sphere_orientation.dart';

enum SphereCaptureReadiness { misaligned, moving, stabilizing, ready }

class SphereCaptureStabilityConfig {
  const SphereCaptureStabilityConfig({
    this.angularToleranceDegrees = 3,
    this.maximumAngularSpeedDegreesPerSecond = 3,
    this.requiredStableDuration = const Duration(milliseconds: 700),
  });

  final double angularToleranceDegrees;
  final double maximumAngularSpeedDegreesPerSecond;
  final Duration requiredStableDuration;
}

/// Funções puras para a decisão de disparo, facilitando testes sem sensores.
class SphereCaptureStability {
  const SphereCaptureStability._();

  static double angularDistanceDegrees(
    SphereOrientation first,
    SphereOrientation second,
  ) {
    final firstNorm = _normalize(first);
    final secondNorm = _normalize(second);
    final dot = (firstNorm.w * secondNorm.w +
            firstNorm.x * secondNorm.x +
            firstNorm.y * secondNorm.y +
            firstNorm.z * secondNorm.z)
        .abs()
        .clamp(0.0, 1.0)
        .toDouble();
    return 2 * math.acos(dot) * 180 / math.pi;
  }

  static SphereCaptureReadiness evaluate({
    required double orientationErrorDegrees,
    required double? angularSpeedDegreesPerSecond,
    required Duration stableDuration,
    SphereCaptureStabilityConfig config = const SphereCaptureStabilityConfig(),
  }) {
    if (orientationErrorDegrees > config.angularToleranceDegrees) {
      return SphereCaptureReadiness.misaligned;
    }
    final speed = angularSpeedDegreesPerSecond;
    if (speed == null || speed > config.maximumAngularSpeedDegreesPerSecond) {
      return SphereCaptureReadiness.moving;
    }
    if (stableDuration < config.requiredStableDuration) {
      return SphereCaptureReadiness.stabilizing;
    }
    return SphereCaptureReadiness.ready;
  }

  static SphereOrientation _normalize(SphereOrientation value) {
    final norm = math.sqrt(
      value.w * value.w +
          value.x * value.x +
          value.y * value.y +
          value.z * value.z,
    );
    if (norm < 1e-12) throw StateError('Quaternion inválido.');
    return SphereOrientation(
      w: value.w / norm,
      x: value.x / norm,
      y: value.y / norm,
      z: value.z / norm,
      timestampNanos: value.timestampNanos,
    );
  }
}
