import 'package:flutter_test/flutter_test.dart';
import 'package:sphere_360/sphere_360.dart';

SphereOrientation quaternion({
  required double w,
  required double x,
  required double y,
  required double z,
}) {
  return SphereOrientation(
    w: w,
    x: x,
    y: y,
    z: z,
    timestampNanos: 0,
  );
}

void main() {
  group('SphereCaptureStability', () {
    test('considera q e -q a mesma orientação', () {
      final q = quaternion(w: 1, x: 0, y: 0, z: 0);
      final negative = quaternion(w: -1, x: 0, y: 0, z: 0);

      expect(SphereCaptureStability.angularDistanceDegrees(q, negative), 0);
    });

    test('mede corretamente uma diferença angular conhecida', () {
      final identity = quaternion(w: 1, x: 0, y: 0, z: 0);
      final quarter = quaternion(
        w: 0.9996573249755573,
        x: 0,
        y: 0,
        z: 0.02617694830787315,
      );

      expect(
        SphereCaptureStability.angularDistanceDegrees(identity, quarter),
        closeTo(3, 0.0001),
      );
    });

    test('distingue desalinhado, movimento, estabilização e pronto', () {
      const config = SphereCaptureStabilityConfig();

      expect(
        SphereCaptureStability.evaluate(
          orientationErrorDegrees: 3.1,
          angularSpeedDegreesPerSecond: 0,
          stableDuration: Duration(seconds: 2),
          config: config,
        ),
        SphereCaptureReadiness.misaligned,
      );
      expect(
        SphereCaptureStability.evaluate(
          orientationErrorDegrees: 2,
          angularSpeedDegreesPerSecond: 3.1,
          stableDuration: Duration(seconds: 2),
          config: config,
        ),
        SphereCaptureReadiness.moving,
      );
      expect(
        SphereCaptureStability.evaluate(
          orientationErrorDegrees: 2,
          angularSpeedDegreesPerSecond: 1,
          stableDuration: Duration(milliseconds: 699),
          config: config,
        ),
        SphereCaptureReadiness.stabilizing,
      );
      expect(
        SphereCaptureStability.evaluate(
          orientationErrorDegrees: 2,
          angularSpeedDegreesPerSecond: 1,
          stableDuration: Duration(milliseconds: 700),
          config: config,
        ),
        SphereCaptureReadiness.ready,
      );
    });

    test('velocidade ausente não libera captura automática', () {
      expect(
        SphereCaptureStability.evaluate(
          orientationErrorDegrees: 0,
          angularSpeedDegreesPerSecond: null,
          stableDuration: Duration(seconds: 2),
        ),
        SphereCaptureReadiness.moving,
      );
    });
  });
}
