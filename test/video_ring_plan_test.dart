import 'package:flutter_test/flutter_test.dart';
import 'package:sphere_360/src/capture/video/video_ring_plan.dart';

void main() {
  test('campo amplo gera três anéis; campo estreito cobre com mais anéis', () {
    for (final fov in [96.0, 70.0, 40.0]) {
      final plan = VideoRingPlan(110, fov);
      final coverage = VideoRingCoverage(plan);
      expect(plan.pitches.length, fov == 96 ? 3 : greaterThan(3));
      for (final pitch in plan.pitches) {
        for (var yaw = 2.0; yaw < 360; yaw += 4) {
          expect(
            coverage.addFrame(heading: yaw, pitch: pitch, speed: 10),
            isTrue,
          );
        }
      }
      expect(coverage.complete, isTrue);
      expect(coverage.coverageMask(180, 90), everyElement(isTrue));
    }
  });

  test('máscara equiretangular é periódica junto ao meridiano inicial', () {
    final coverage = VideoRingCoverage(VideoRingPlan(110, 96));
    coverage.addFrame(heading: 2, pitch: 0, speed: 15);
    final mask = coverage.coverageMask(360, 180);
    expect(mask[90 * 360], isTrue);
    expect(mask[90 * 360 + 359], isTrue);
    expect(mask[90 * 360 + 180], isFalse);
    final (png, sphericalPercent) = buildVideoCoverageMask(coverage);
    expect(png.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
    expect(sphericalPercent, inInclusiveRange(8, 12));
  });

  test('ida e volta repete bins e não completa o giro', () {
    final coverage = VideoRingCoverage(VideoRingPlan(110, 96));
    for (var turn = 0; turn < 6; turn++) {
      for (final yaw in [-2.0, 2.0, 6.0, 2.0, -2.0]) {
        coverage.addFrame(heading: yaw, pitch: 0, speed: 15);
      }
    }
    expect(coverage.ringProgress, closeTo(3 / 90, 1e-8));
    expect(coverage.addFrame(heading: 14, pitch: 10, speed: 15), isFalse);
    expect(coverage.addFrame(heading: 14, pitch: 0, speed: 50), isFalse);
    expect(coverage.complete, isFalse);
  });
}
