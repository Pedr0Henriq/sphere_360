import 'package:flutter_test/flutter_test.dart';
import 'package:sphere_360/sphere_360.dart';

void main() {
  test('adapta o plano à referência inicial sem perder a direção', () {
    final plan = SphereCaptureOptimizer(
      horizontalFov: 79.1,
      verticalFov: 95.51,
      sampleCount: 128,
      candidateCount: 32,
    ).optimize(maximumPhotographs: 4);

    const reference = SphereOrientation(
      w: 0.7071067812,
      x: 0,
      y: -0.7071067812,
      z: 0,
      timestampNanos: 0,
    );
    final adapted = SphereCapturePlanAdapter.toTargets(
      plan,
      referenceOrientation: reference,
    );

    expect(adapted.length, plan.targetCount);
    expect(adapted.map((target) => target.id).toSet().length, adapted.length);
    expect(adapted.every((target) => target.orientation != null), isTrue);

    final originalDirection = SphereCameraDirection.fromOrientation(
      plan.orientations.first,
    );
    final adaptedDirection = SphereCameraDirection.fromOrientation(
      adapted.first.orientation!,
    );
    expect(
      adaptedDirection.elevation,
      closeTo(originalDirection.elevation, 0.001),
    );
    expect(
      adaptedDirection.heading,
      closeTo((originalDirection.heading + 90) % 360, 0.001),
    );
  });
}
