import 'package:flutter_test/flutter_test.dart';
import 'package:sphere_360/src/capture/guidance/sphere_sweep_capture_tracker.dart';
import 'package:sphere_360/src/capture/optimization/sphere_capture_optimizer.dart';
import 'package:sphere_360/src/orientation/sphere_orientation.dart';

SphereOrientation _pose(
  double heading,
  double elevation, {
  required int timeMs,
  double? speedDegPerSec,
}) {
  final base = SphereCaptureOptimizer.orientationForDirection(
    heading: heading,
    elevation: elevation,
  );
  return SphereOrientation(
    w: base.w,
    x: base.x,
    y: base.y,
    z: base.z,
    timestampNanos: timeMs * 1000000,
    angularVelocityDegreesPerSecond: speedDegPerSec,
  );
}

void main() {
  test('dispara captura continuamente conforme gira sem exigir parada', () {
    final tracker = SphereSweepCaptureTracker(horizontalFovDegrees: 60);

    // 1o frame dispara imediatamente
    final first = tracker.evaluate(
      orientation: _pose(0, 0, timeMs: 0, speedDegPerSec: 15),
      isBusy: false,
    );
    expect(first.shouldCapture, isTrue);
    tracker.markCaptured(0);

    // Ainda perto do 1o frame (15° < passo ~43°): não dispara
    final tooClose = tracker.evaluate(
      orientation: _pose(15, 0, timeMs: 300, speedDegPerSec: 20),
      isBusy: false,
    );
    expect(tooClose.shouldCapture, isFalse);
    expect(tooClose.feedback, SphereSweepFeedback.sweeping);

    // Girando rápido demais (>45°/s): avisa e não captura borrado
    final tooFast = tracker.evaluate(
      orientation: _pose(50, 0, timeMs: 600, speedDegPerSec: 70),
      isBusy: false,
    );
    expect(tooFast.shouldCapture, isFalse);
    expect(tooFast.feedback, SphereSweepFeedback.tooFast);

    // Em velocidade suave e além do passo angular: dispara automaticamente
    final next = tracker.evaluate(
      orientation: _pose(50, 0, timeMs: 900, speedDegPerSec: 25),
      isBusy: false,
    );
    expect(next.shouldCapture, isTrue);
  });

  test('completa cobertura 360° ao varrer o círculo horizontal', () {
    final tracker = SphereSweepCaptureTracker(horizontalFovDegrees: 60);
    for (var angle = 0; angle < 360; angle += 45) {
      tracker.markCaptured(angle.toDouble());
    }
    expect(tracker.isComplete, isTrue);
    expect(tracker.coveredDegrees, closeTo(360, 10));

    final eval = tracker.evaluate(
      orientation: _pose(0, 0, timeMs: 1000, speedDegPerSec: 10),
      isBusy: false,
    );
    expect(eval.feedback, SphereSweepFeedback.complete);
    expect(eval.shouldCapture, isFalse);
  });
}
