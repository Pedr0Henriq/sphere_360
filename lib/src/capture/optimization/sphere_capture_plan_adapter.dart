import 'dart:math' as math;

import '../../orientation/sphere_orientation.dart';
import '../guidance/sphere_capture_guide.dart';
import 'sphere_capture_optimizer.dart';
import '../planning/spherical_capture_planner.dart';

/// Adapta um plano calculado em um referencial horizontal arbitrário para a
/// direção para a qual o aparelho estava apontado ao iniciar a captura.
class SphereCapturePlanAdapter {
  const SphereCapturePlanAdapter._();

  static List<SphereCaptureTarget> toTargets(
    SphereCapturePlan plan, {
    required SphereOrientation referenceOrientation,
    double rollToleranceDegrees = 12.0,
  }) {
    final reference = SphereCameraDirection.fromOrientation(
      referenceOrientation,
    );
    final headingDelta = reference.heading - plan.initialHeading;
    final yaw = _globalHeadingRotation(headingDelta);

    return List.unmodifiable([
      for (var index = 0; index < plan.targets.length; index++)
        _adaptTarget(
          plan.targets[index],
          plan.orientations[index],
          yaw,
          headingDelta,
          rollToleranceDegrees,
        ),
    ]);
  }

  static List<SphereCaptureTarget> toSphericalTargets(
    SphericalCapturePlan plan, {
    required SphereOrientation referenceOrientation,
    double rollToleranceDegrees = 12.0,
  }) {
    final reference = SphereCameraDirection.fromOrientation(
      referenceOrientation,
    );
    final headingDelta = reference.heading;
    final canonicalReference = SphereCaptureOptimizer.orientationForDirection(
      heading: reference.heading,
      elevation: reference.elevation,
    );

    return List.unmodifiable([
      for (final target in plan.targets)
        SphereCaptureTarget(
          id: target.id,
          sourcePlanId: target.id,
          heading: _normalizeHeading(target.heading + headingDelta),
          elevation: target.elevation,
          orientation: _multiply(
            _multiply(
              referenceOrientation,
              _inverse(canonicalReference),
            ),
            target.orientation,
          ),
          rollToleranceDegrees: rollToleranceDegrees,
        ),
    ]);
  }

  static SphereCaptureTarget _adaptTarget(
    SphereCaptureTarget target,
    SphereOrientation plannedOrientation,
    SphereOrientation yaw,
    double headingDelta,
    double rollToleranceDegrees,
  ) {
    return SphereCaptureTarget(
      id: target.id,
      sourcePlanId: target.id,
      heading: _normalizeHeading(target.heading + headingDelta),
      elevation: target.elevation,
      orientation: _multiply(yaw, plannedOrientation),
      rollToleranceDegrees: rollToleranceDegrees,
    );
  }

  // O heading cresce de +Y em direção a +X. Por isso a rotação equivalente
  // no sistema cartesiano usual usa o eixo vertical negativo.
  static SphereOrientation _globalHeadingRotation(double headingDegrees) {
    final halfAngle = -headingDegrees * math.pi / 360.0;
    return SphereOrientation(
      w: math.cos(halfAngle),
      x: 0,
      y: 0,
      z: math.sin(halfAngle),
      timestampNanos: 0,
    );
  }

  static double _normalizeHeading(double heading) =>
      (heading % 360 + 360) % 360;

  static SphereOrientation _multiply(SphereOrientation a, SphereOrientation b) {
    return SphereOrientation(
      w: a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
      x: a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
      y: a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
      z: a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w,
      timestampNanos: b.timestampNanos,
    );
  }

  static SphereOrientation _inverse(SphereOrientation value) {
    return SphereOrientation(
      w: value.w,
      x: -value.x,
      y: -value.y,
      z: -value.z,
      timestampNanos: value.timestampNanos,
    );
  }
}
