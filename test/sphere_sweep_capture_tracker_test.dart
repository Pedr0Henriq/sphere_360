import 'package:flutter_test/flutter_test.dart';
import 'package:sphere_360/src/capture/guidance/sphere_sweep_capture_tracker.dart';
import 'package:sphere_360/src/capture/optimization/sphere_capture_optimizer.dart';
import 'package:sphere_360/src/capture/planning/sphere_capture_plan_runner.dart';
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
  test('dispara captura continuamente conforme gira em velocidade suave', () {
    final tracker = SphereSweepCaptureTracker(horizontalFovDegrees: 60);

    // 1o frame dispara imediatamente
    final first = tracker.evaluate(
      orientation: _pose(0, 0, timeMs: 0, speedDegPerSec: 10),
      isBusy: false,
    );
    expect(first.shouldCapture, isTrue);
    tracker.markCapturedOrientation(_pose(0, 0, timeMs: 0));

    // Ainda perto do 1o frame (15° < passo ~37°): não dispara
    final tooClose = tracker.evaluate(
      orientation: _pose(15, 0, timeMs: 300, speedDegPerSec: 12),
      isBusy: false,
    );
    expect(tooClose.shouldCapture, isFalse);
    expect(tooClose.feedback, SphereSweepFeedback.sweeping);

    // Girando rápido demais (>18°/s): avisa e evita borrão/atraso de pose
    final tooFast = tracker.evaluate(
      orientation: _pose(45, 0, timeMs: 600, speedDegPerSec: 30),
      isBusy: false,
    );
    expect(tooFast.shouldCapture, isFalse);
    expect(tooFast.feedback, SphereSweepFeedback.tooFast);

    // Em velocidade suave (<=18°/s) e além do passo angular: dispara automaticamente
    final next = tracker.evaluate(
      orientation: _pose(45, 0, timeMs: 900, speedDegPerSec: 12),
      isBusy: false,
    );
    expect(next.shouldCapture, isTrue);
  });

  test('completa 100% da cobertura 360° ao varrer o círculo horizontal', () {
    final tracker = SphereSweepCaptureTracker(horizontalFovDegrees: 60);
    for (var angle = 0; angle < 360; angle += 45) {
      tracker.markCapturedOrientation(_pose(angle.toDouble(), 0, timeMs: angle));
    }
    expect(tracker.isComplete, isTrue);
    expect(tracker.coverageFraction, 1.0);

    final eval = tracker.evaluate(
      orientation: _pose(0, 0, timeMs: 1000, speedDegPerSec: 8),
      isBusy: false,
    );
    expect(eval.feedback, SphereSweepFeedback.complete);
    expect(eval.shouldCapture, isFalse);
  });

  test('modo esfera 360° usa projeção retangular real e preenche buracos', () {
    final tracker = SphereSweepCaptureTracker(
      horizontalFovDegrees: 60,
      verticalFovDegrees: 75,
      mode: SphereCaptureMode.fullSphere,
    );

    // Captura todo o anel horizontal (elevação 0)
    for (var angle = 0; angle < 360; angle += 40) {
      tracker.markCapturedOrientation(_pose(angle.toDouble(), 0, timeMs: angle));
    }
    expect(tracker.isComplete, isFalse);

    // Inclinando para o teto (+55°): não bloqueia inclinação e dispara captura
    final upper = tracker.evaluate(
      orientation: _pose(0, 55, timeMs: 500, speedDegPerSec: 10),
      isBusy: false,
    );
    expect(upper.shouldCapture, isTrue);
    expect(upper.feedback, SphereSweepFeedback.sweepUpper);

    // Após cobrir o anel superior, orienta o usuário a varrer o chão
    for (var angle = 0; angle < 360; angle += 45) {
      tracker.markCapturedOrientation(_pose(angle.toDouble(), 55, timeMs: 600 + angle));
    }
    tracker.markCapturedOrientation(_pose(0, 90, timeMs: 1100));
    final afterUpper = tracker.evaluate(
      orientation: _pose(0, -55, timeMs: 1500, speedDegPerSec: 10),
      isBusy: false,
    );
    expect(afterUpper.shouldCapture, isTrue);
    expect(afterUpper.feedback, SphereSweepFeedback.sweepLower);
  });
}
