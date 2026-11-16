import '../guidance/sphere_capture_guide.dart';
import '../models/sphere_capture_session.dart';
import '../optimization/sphere_capture_optimizer.dart';
import '../../orientation/sphere_orientation.dart';
import 'sphere_coverage_estimator.dart';

class SphereCaptureCoverageReport {
  const SphereCaptureCoverageReport({
    required this.plannedPhotoCount,
    required this.capturedPhotoCount,
    required this.horizontalFov,
    required this.verticalFov,
    required this.plannedCoveragePercent,
    required this.coveragePercent,
    required this.overlapPercent,
    required this.uncoveredPercent,
    required this.connectedComponents,
    required this.isolatedPhotos,
  });

  final int plannedPhotoCount;
  final int capturedPhotoCount;
  final double horizontalFov;
  final double verticalFov;
  final double plannedCoveragePercent;
  final double coveragePercent;
  final double overlapPercent;
  final double uncoveredPercent;
  final int connectedComponents;
  final int isolatedPhotos;

  factory SphereCaptureCoverageReport.calculate({
    required SphereCaptureGuide guide,
    required Iterable<SphereCapturedFrame> frames,
    required double horizontalFov,
    required double verticalFov,
    int sampleCount = 4096,
  }) {
    final estimator = SphereCoverageEstimator(
      horizontalFov: horizontalFov,
      verticalFov: verticalFov,
      sampleCount: sampleCount,
    );
    final plannedOrientations = [
      for (final target in guide.targets)
        SphereCaptureOptimizer.orientationForDirection(
          heading: target.heading,
          elevation: target.elevation,
        ),
    ];
    final planned = estimator.estimate(plannedOrientations);

    final capturedTargets = <SphereCaptureTarget>[];
    final capturedOrientations = <SphereOrientation>[];
    for (final frame in frames) {
      final targetId = frame.targetId;
      final orientation = frame.orientation;
      if (targetId == null || orientation == null) continue;
      final target = guide.targets.where((item) => item.id == targetId);
      if (target.isEmpty) continue;
      capturedTargets.add(target.first);
      capturedOrientations.add(orientation);
    }

    final actual = estimator.estimate(capturedOrientations);
    final graph =
        SphereCaptureOptimizer(
          horizontalFov: horizontalFov,
          verticalFov: verticalFov,
          sampleCount: sampleCount,
          candidateCount: 1,
          minimumPairOverlap: 0.25,
        ).analyzeGraph(
          targets: capturedTargets,
          orientations: capturedOrientations,
        );

    return SphereCaptureCoverageReport(
      plannedPhotoCount: guide.totalCount,
      capturedPhotoCount: capturedOrientations.length,
      horizontalFov: horizontalFov,
      verticalFov: verticalFov,
      plannedCoveragePercent: planned.coveragePercent,
      coveragePercent: actual.coveragePercent,
      overlapPercent: actual.overlapPercent,
      uncoveredPercent: actual.uncoveredPercent,
      connectedComponents: graph.connectedComponents,
      isolatedPhotos: graph.isolatedIds.length,
    );
  }
}
