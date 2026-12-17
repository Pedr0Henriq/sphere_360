import 'package:flutter/foundation.dart';

import '../../camera/backends/sphere_camera_backend.dart';
import '../../camera/models/camera_optics.dart';
import '../../logging/sphere_logger.dart';
import '../../orientation/sphere_orientation.dart';
import '../guidance/sphere_capture_guide.dart';
import 'camera_geometry.dart';
import 'spherical_capture_planner.dart';

class ComputedCaptureTarget {
  final String id;
  final double heading;
  final double elevation;
  final String? sourcePlanId;

  const ComputedCaptureTarget({
    required this.id,
    required this.heading,
    required this.elevation,
    this.sourcePlanId,
  });
}

class ComputedCapturePlan {
  final String planId;
  final bool useGuided16;
  final double initialHeading;
  final List<ComputedCaptureTarget> targets;
  final double? nominalCoveragePercent;
  final double? robustCoveragePercent;

  const ComputedCapturePlan({
    required this.planId,
    required this.useGuided16,
    required this.initialHeading,
    this.targets = const [],
    this.nominalCoveragePercent,
    this.robustCoveragePercent,
  });

  SphereCaptureGuide toGuide() {
    if (useGuided16) {
      return SphereCaptureGuide.fromGuided16(initialHeading: initialHeading);
    }
    if (targets.isNotEmpty) {
      return SphereCaptureGuide.fromTargets([
        for (final target in targets)
          SphereCaptureTarget(
            id: target.id,
            heading: target.heading,
            elevation: target.elevation,
            sourcePlanId: target.sourcePlanId,
          ),
      ]);
    }
    return SphereCaptureGuide.fromStructured16(initialHeading: initialHeading);
  }
}

class CapturePlanRequest {
  final double horizontalFov;
  final double verticalFov;
  final double angularToleranceDegrees;
  final double initialHeading;
  final bool useGuided16;

  const CapturePlanRequest({
    required this.horizontalFov,
    required this.verticalFov,
    required this.angularToleranceDegrees,
    required this.initialHeading,
    required this.useGuided16,
  });
}

/// Resolve o FOV efetivo em retrato, considerando rotação do sensor e
/// eventual recorte de proporção do stream de preview/captura.
CameraGeometry resolveEffectivePortraitFov(
  CameraOptics optics, {
  SphereCameraBackend? backend,
}) {
  final sensorQuarterTurns =
      ((optics.sensorOrientationDeg ?? 0) / 90).round() % 4;
  final swapsFovAxes = sensorQuarterTurns.isOdd;
  final rawHorizontalFov = swapsFovAxes
      ? optics.estimatedVerticalFovDeg!
      : optics.estimatedHorizontalFovDeg!;
  final rawVerticalFov = swapsFovAxes
      ? optics.estimatedHorizontalFovDeg!
      : optics.estimatedVerticalFovDeg!;

  var geometry = CameraGeometry(
    horizontalFovDegrees: rawHorizontalFov,
    verticalFovDegrees: rawVerticalFov,
  );
  if (backend != null && backend.isInitialized) {
    try {
      final displayed = backend
          .previewGeometry(screenQuarterTurns: 0)
          .displayedSize;
      if (displayed.width > 0 && displayed.height > 0) {
        geometry = geometry.croppedToAspect(displayed.width / displayed.height);
      }
    } catch (_) {
      // Mantém o FOV do sensor caso o preview ainda não informe dimensões.
    }
  }
  return geometry;
}

class PreparedCaptureGuide {
  final SphereCaptureGuide guide;
  final SphereCaptureTarget? initialTarget;
  final String planId;
  final double horizontalFov;
  final double verticalFov;
  final String? infoMessage;

  const PreparedCaptureGuide({
    required this.guide,
    required this.initialTarget,
    required this.planId,
    required this.horizontalFov,
    required this.verticalFov,
    this.infoMessage,
  });
}

/// Calcula o plano de captura ideal em isolate dedicado e devolve o guia
/// pronto para uso (ou `null` se nenhum plano de até 48 fotos cobrir a esfera).
Future<PreparedCaptureGuide?> prepareGuidedCapturePlan({
  required SphereOrientation orientation,
  required CameraOptics optics,
  required SphereCameraBackend? backend,
  required double angularToleranceDegrees,
  required bool useGuided16,
}) async {
  final geometry = resolveEffectivePortraitFov(optics, backend: backend);
  final horizontalFov = geometry.horizontalFovDegrees;
  final verticalFov = geometry.verticalFovDegrees;
  final direction = SphereCameraDirection.fromOrientation(orientation);

  final computed = await runCapturePlanComputation(
    CapturePlanRequest(
      horizontalFov: horizontalFov,
      verticalFov: verticalFov,
      angularToleranceDegrees: angularToleranceDegrees,
      initialHeading: direction.heading,
      useGuided16: useGuided16,
    ),
  );
  if (computed == null) return null;

  final guide = computed.toGuide();
  final infoMessage =
      computed.nominalCoveragePercent != null &&
          computed.robustCoveragePercent != null
      ? 'Plano otimizado: ${guide.targets.length} fotos, '
            'cobertura estimada de '
            '${computed.nominalCoveragePercent!.toStringAsFixed(1)}% '
            '(robusta: ${computed.robustCoveragePercent!.toStringAsFixed(1)}%).'
      : null;

  if (kDebugMode) {
    SphereLogger.info(
      'Plano ${computed.planId}; ${guide.targets.length} fotos; '
      'FOV ${horizontalFov.toStringAsFixed(2)}° x '
      '${verticalFov.toStringAsFixed(2)}°',
      tag: 'Planner',
    );
  }

  return PreparedCaptureGuide(
    guide: guide,
    initialTarget: guide.nearest(direction, orientation: orientation)?.target,
    planId: computed.planId,
    horizontalFov: horizontalFov,
    verticalFov: verticalFov,
    infoMessage: infoMessage,
  );
}

/// Executa o planejamento de alvos em isolate dedicado sem travar a UI.
Future<ComputedCapturePlan?> runCapturePlanComputation(
  CapturePlanRequest request,
) {
  return compute(computeCapturePlanInIsolate, request);
}

ComputedCapturePlan? computeCapturePlanInIsolate(CapturePlanRequest request) {
  final horizontalFov = request.horizontalFov;
  final verticalFov = request.verticalFov;
  final angularToleranceDegrees = request.angularToleranceDegrees;
  final initialHeading = request.initialHeading;
  final useGuided16 = request.useGuided16;

  if (!useGuided16) {
    return ComputedCapturePlan(
      planId: 'structured16',
      useGuided16: false,
      initialHeading: initialHeading,
    );
  }

  final fixedPlan = SphericalCapturePlanner(
    SphericalCapturePlannerConfig(
      horizontalFovDegrees: horizontalFov,
      verticalFovDegrees: verticalFov,
      angularToleranceDegrees: angularToleranceDegrees,
      rollUncertaintyDegrees: 0,
      sampleCount: 512,
      minimumCoveragePercent: 99.5,
      minimumRobustCoveragePercent: 98,
    ),
  ).guided16(initialHeading: initialHeading);

  if (fixedPlan.valid) {
    return ComputedCapturePlan(
      planId: 'guided16',
      useGuided16: true,
      initialHeading: initialHeading,
    );
  }

  // Procura a menor distribuição em anéis validada para o FOV medido,
  // com cobertura robusta e fallback para lentes mais estreitas.
  var adaptivePlan = SphericalCapturePlanner(
    SphericalCapturePlannerConfig(
      horizontalFovDegrees: horizontalFov,
      verticalFovDegrees: verticalFov,
      targetOverlap: 0.20,
      angularToleranceDegrees: angularToleranceDegrees,
      rollUncertaintyDegrees: 0,
      sampleCount: 512,
      minimumCoveragePercent: 99.5,
      minimumRobustCoveragePercent: 98,
      minimumPairOverlap: 0.15,
      maximumPhotographs: 48,
      maximumCandidates: 240,
    ),
  ).findBest(initialHeading: initialHeading);

  adaptivePlan ??= SphericalCapturePlanner(
    SphericalCapturePlannerConfig(
      horizontalFovDegrees: horizontalFov,
      verticalFovDegrees: verticalFov,
      targetOverlap: 0.12,
      angularToleranceDegrees: angularToleranceDegrees,
      rollUncertaintyDegrees: 0,
      sampleCount: 512,
      minimumCoveragePercent: 98.5,
      minimumRobustCoveragePercent: 95,
      minimumPairOverlap: 0.08,
      maximumPhotographs: 48,
      maximumCandidates: 240,
    ),
  ).findBest(initialHeading: initialHeading);

  if (adaptivePlan == null) {
    return null;
  }

  return ComputedCapturePlan(
    planId: adaptivePlan.id,
    useGuided16: false,
    initialHeading: initialHeading,
    targets: [
      for (final target in adaptivePlan.targets)
        ComputedCaptureTarget(
          id: target.id,
          heading: target.heading,
          elevation: target.elevation,
          sourcePlanId: adaptivePlan.id,
        ),
    ],
    nominalCoveragePercent: adaptivePlan.nominal.coveragePercent,
    robustCoveragePercent: adaptivePlan.robust.coveragePercent,
  );
}
