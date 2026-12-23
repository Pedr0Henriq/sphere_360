import 'dart:math' as math;

import 'package:flutter/foundation.dart';

import '../../camera/backends/sphere_camera_backend.dart';
import '../../camera/models/camera_optics.dart';
import '../../logging/sphere_logger.dart';
import '../../orientation/sphere_orientation.dart';
import '../guidance/sphere_capture_guide.dart';
import '../optimization/sphere_capture_optimizer.dart';
import 'camera_geometry.dart';

/// Modo de cobertura escolhido pelo usuário antes de iniciar a captura.
enum SphereCaptureMode {
  /// Um único giro horizontal 360° (ou parcial, encerrando antes), rápido e
  /// sem necessidade de capturar teto e chão.
  horizontal,

  /// Esfera 360° × 180° completa (horizontal, teto e chão).
  fullSphere,
}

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
  final SphereCaptureMode mode;

  const CapturePlanRequest({
    required this.horizontalFov,
    required this.verticalFov,
    required this.angularToleranceDegrees,
    required this.initialHeading,
    required this.useGuided16,
    this.mode = SphereCaptureMode.fullSphere,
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
        // O FOV acima já está transposto para retrato (largura <= altura).
        // No Camera2 com handlesCropAndRotation=true, previewGeometry devolve
        // dimensões brutas em paisagem; normalizar para retrato evita cortar
        // verticalFov em ~40%.
        final portraitWidth = displayed.width < displayed.height
            ? displayed.width
            : displayed.height;
        final portraitHeight = displayed.width < displayed.height
            ? displayed.height
            : displayed.width;
        geometry = geometry.croppedToAspect(portraitWidth / portraitHeight);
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
  SphereCaptureMode mode = SphereCaptureMode.fullSphere,
}) async {
  final geometry = resolveEffectivePortraitFov(optics, backend: backend);
  final horizontalFov = geometry.horizontalFovDegrees;
  final verticalFov = geometry.verticalFovDegrees;
  final direction = SphereCameraDirection.fromOrientation(orientation);

  final stopwatch = Stopwatch()..start();
  final computed = await runCapturePlanComputation(
    CapturePlanRequest(
      horizontalFov: horizontalFov,
      verticalFov: verticalFov,
      angularToleranceDegrees: angularToleranceDegrees,
      initialHeading: direction.heading,
      useGuided16: useGuided16,
      mode: mode,
    ),
  );
  stopwatch.stop();
  if (computed == null) return null;

  final guide = computed.toGuide();
  final infoMessage = mode == SphereCaptureMode.horizontal
      ? 'Modo rápido: ${guide.targets.length} fotos na horizontal '
            '(você pode finalizar antes para capturar só um trecho).'
      : computed.nominalCoveragePercent != null &&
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
      '${verticalFov.toStringAsFixed(2)}° '
      '(${stopwatch.elapsedMilliseconds} ms)',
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

  if (request.mode == SphereCaptureMode.horizontal) {
    final effectiveStep = (horizontalFov * 0.75).clamp(20.0, 90.0);
    final count = (360.0 / effectiveStep).ceil().clamp(6, 14);
    final planId = 'horizontal_$count';
    return ComputedCapturePlan(
      planId: planId,
      useGuided16: false,
      initialHeading: initialHeading,
      targets: [
        for (var i = 0; i < count; i++)
          ComputedCaptureTarget(
            id: '${planId}_$i',
            heading: ((initialHeading + i * 360.0 / count) % 360 + 360) % 360,
            elevation: 0,
            sourcePlanId: planId,
          ),
      ],
    );
  }

  if (!useGuided16) {
    return ComputedCapturePlan(
      planId: 'structured16',
      useGuided16: false,
      initialHeading: initialHeading,
    );
  }

  final validator = SphericalCoverageValidator(
    geometry: CameraGeometry(
      horizontalFovDegrees: horizontalFov,
      verticalFovDegrees: verticalFov,
    ),
    sampling: const SphericalSamplingConfig(sampleCount: 1024),
  );

  // 1) Verifica rapidamente o layout padrão guided16 (8 + 4 + 4).
  final guided16Targets = SphereCaptureGuide.fromGuided16(
    initialHeading: initialHeading,
  ).targets;
  final guided16Orientations = [
    for (final t in guided16Targets)
      SphereCaptureOptimizer.orientationForDirection(
        heading: t.heading,
        elevation: t.elevation,
      ),
  ];
  final guided16Nominal = validator.validate(guided16Orientations);
  if (guided16Nominal.coveragePercent >= 99.0) {
    final guided16Robust = validator.validate(
      guided16Orientations,
      orientationPerturbationDegrees: angularToleranceDegrees,
    );
    if (guided16Robust.coveragePercent >= 97.5) {
      return ComputedCapturePlan(
        planId: 'guided16',
        useGuided16: true,
        initialHeading: initialHeading,
        nominalCoveragePercent: guided16Nominal.coveragePercent,
        robustCoveragePercent: guided16Robust.coveragePercent,
      );
    }
  }

  // 2) Construtor analítico O(1) de anéis esféricos para qualquer FOV:
  // avalia apenas poucas configurações compactas (< 20 ms mesmo em celulares
  // de entrada) em vez de uma busca combinatória de centenas de candidatos.
  ComputedCapturePlan? bestPlan;
  double bestRobust = -1;

  for (final overlap in const [0.28, 0.24, 0.20, 0.16]) {
    for (final includePoles in const [false, true]) {
      final targets = _buildAnalyticalRingTargets(
        horizontalFov: horizontalFov,
        verticalFov: verticalFov,
        overlap: overlap,
        includePoles: includePoles,
        initialHeading: initialHeading,
      );
      if (targets.length > 48) continue;
      if (bestPlan != null && targets.length > bestPlan.targets.length) {
        continue;
      }

      final orientations = [
        for (final t in targets)
          SphereCaptureOptimizer.orientationForDirection(
            heading: t.heading,
            elevation: t.elevation,
          ),
      ];
      final nominal = validator.validate(orientations);
      if (nominal.coveragePercent < 99.8) continue;

      final robust = validator.validate(
        orientations,
        orientationPerturbationDegrees: angularToleranceDegrees,
      );
      if (robust.coveragePercent < 98.0) continue;

      final isBetter =
          bestPlan == null ||
          targets.length < bestPlan.targets.length ||
          (targets.length == bestPlan.targets.length &&
              robust.coveragePercent > bestRobust);
      if (isBetter) {
        bestRobust = robust.coveragePercent;
        final planId = 'analytical_${targets.length}';
        bestPlan = ComputedCapturePlan(
          planId: planId,
          useGuided16: false,
          initialHeading: initialHeading,
          targets: [
            for (final t in targets)
              ComputedCaptureTarget(
                id: t.id,
                heading: t.heading,
                elevation: t.elevation,
                sourcePlanId: planId,
              ),
          ],
          nominalCoveragePercent: nominal.coveragePercent,
          robustCoveragePercent: robust.coveragePercent,
        );
      }
    }
  }

  return bestPlan;
}

List<ComputedCaptureTarget> _buildAnalyticalRingTargets({
  required double horizontalFov,
  required double verticalFov,
  required double overlap,
  required bool includePoles,
  required double initialHeading,
}) {
  final stepV = math.max(15.0, verticalFov * (1.0 - overlap));
  // Uma foto retangular no polo (zênite/nadir) só garante cobertura em 360°
  // dentro do seu círculo inscrito de raio min(HFOV, VFOV) / 2.
  final poleRadius = math.min(horizontalFov, verticalFov) * 0.5;
  final double limit;
  final int halfRings;
  if (includePoles) {
    limit = (90.0 - poleRadius - verticalFov * 0.5 * (1.0 - overlap))
        .clamp(0.0, 65.0);
    if (limit < 12.0) {
      halfRings = 0;
    } else if (limit <= verticalFov * (1.0 - overlap * 0.8)) {
      halfRings = 1;
    } else {
      halfRings = math.max(1, (limit / stepV).ceil());
    }
  } else {
    limit = math.max(0.0, 90.0 - verticalFov * 0.44);
    halfRings = limit < 10.0 ? 0 : math.max(1, (limit / stepV).ceil());
  }

  // Sempre número ímpar de anéis simétricos em torno de 0° para manter o
  // anel do horizonte (evitando emendas cortando portas/paredes ao meio).
  final elevations = halfRings == 0
      ? const [0.0]
      : [
          for (var r = -halfRings; r <= halfRings; r++)
            r * limit / halfRings,
        ];

  final targets = <ComputedCaptureTarget>[];
  if (includePoles) {
    targets.add(
      ComputedCaptureTarget(
        id: 'ring_zenith',
        heading: ((initialHeading % 360) + 360) % 360,
        elevation: 90,
      ),
    );
  }
  for (var ringIndex = 0; ringIndex < elevations.length; ringIndex++) {
    final elevation = elevations[ringIndex];
    final cosEl = math.cos(elevation * math.pi / 180.0).clamp(0.20, 1.0);
    final stepH = math.max(18.0, horizontalFov * (1.0 - overlap));
    final count = (360.0 * cosEl / stepH).ceil().clamp(4, 16);
    final phase = ringIndex.isOdd ? 0.5 : 0.0;
    for (var i = 0; i < count; i++) {
      final heading =
          ((initialHeading + (i + phase) * 360.0 / count) % 360 + 360) % 360;
      targets.add(
        ComputedCaptureTarget(
          id: 'ring_${ringIndex}_$i',
          heading: heading,
          elevation: elevation,
        ),
      );
    }
  }
  if (includePoles) {
    targets.add(
      ComputedCaptureTarget(
        id: 'ring_nadir',
        heading: ((initialHeading % 360) + 360) % 360,
        elevation: -90,
      ),
    );
  }
  return targets;
}
