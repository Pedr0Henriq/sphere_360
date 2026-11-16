import 'package:flutter_test/flutter_test.dart';
import 'package:sphere_360/sphere_360.dart';

void main() {
  SphereOrientation orientationFor(SphereCaptureTarget target) {
    return SphereCaptureOptimizer.orientationForDirection(
      heading: target.heading,
      elevation: target.elevation,
    );
  }

  test('calcula relatório incompleto usando somente três frames', () {
    final guide = SphereCaptureGuide.fromStructured16(initialHeading: 0);
    final frames = [
      for (final target in guide.targets.take(3))
        SphereCapturedFrame(
          path: '/tmp/${target.id}.jpg',
          capturedAt: DateTime(2026),
          targetId: target.id,
          orientation: orientationFor(target),
        ),
    ];

    final report = SphereCaptureCoverageReport.calculate(
      guide: guide,
      frames: frames,
      horizontalFov: 79.10,
      verticalFov: 95.51,
      sampleCount: 512,
    );

    expect(report.plannedPhotoCount, 16);
    expect(report.capturedPhotoCount, 3);
    expect(report.plannedCoveragePercent, greaterThan(report.coveragePercent));
    expect(report.uncoveredPercent, greaterThan(0));
  });

  test('calcula relatório completo com dezesseis frames', () {
    final guide = SphereCaptureGuide.fromStructured16(initialHeading: 20);
    final frames = [
      for (final target in guide.targets)
        SphereCapturedFrame(
          path: '/tmp/${target.id}.jpg',
          capturedAt: DateTime(2026),
          targetId: target.id,
          orientation: orientationFor(target),
        ),
    ];

    final report = SphereCaptureCoverageReport.calculate(
      guide: guide,
      frames: frames,
      horizontalFov: 79.10,
      verticalFov: 95.51,
      sampleCount: 512,
    );

    expect(report.capturedPhotoCount, 16);
    expect(report.coveragePercent, greaterThan(99));
    expect(report.connectedComponents, 1);
  });

  test('sessão sem frames não é confundida com cobertura completa', () {
    final guide = SphereCaptureGuide.fromStructured16(initialHeading: 0);
    final report = SphereCaptureCoverageReport.calculate(
      guide: guide,
      frames: const [],
      horizontalFov: 79.10,
      verticalFov: 95.51,
      sampleCount: 256,
    );

    expect(report.capturedPhotoCount, 0);
    expect(report.coveragePercent, 0);
    expect(report.uncoveredPercent, 100);
  });
}
