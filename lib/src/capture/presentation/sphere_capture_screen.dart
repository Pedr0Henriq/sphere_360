import 'dart:io';
import 'dart:async';
import 'dart:isolate';
import 'dart:ui' as ui;

import '../../camera/backends/camera2_backend.dart';
import '../../camera/backends/flutter_camera_backend.dart';
import '../../camera/backends/sphere_camera_backend.dart';
import '../../orientation/sphere_orientation.dart';
import '../../orientation/sphere_orientation_service.dart';
import '../../orientation/sphere_orientation_history.dart';
import '../guidance/sphere_capture_guide.dart';
import '../guidance/sphere_capture_stability.dart';
import '../coverage/sphere_capture_coverage_report.dart';
import '../validation/sphere_capture_visual_validation.dart';
import 'widgets/sphere_coverage_panel.dart';
import 'widgets/sphere_incremental_preview.dart';
import '../../camera/models/camera_optics.dart';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:image_size_getter/image_size_getter.dart';
import 'package:image_size_getter/file_input.dart';

import 'dart:math' as math;

import '../models/sphere_capture_session.dart';
import '../services/sphere_session_store.dart';
import '../services/sphere_panorama_service.dart';
import '../../camera/models/sphere_camera_option.dart';
import '../planning/camera_geometry.dart';
import '../planning/spherical_capture_planner.dart';
import '../../logging/sphere_logger.dart';

class _ComputedCaptureTarget {
  final String id;
  final double heading;
  final double elevation;
  final String? sourcePlanId;

  const _ComputedCaptureTarget({
    required this.id,
    required this.heading,
    required this.elevation,
    this.sourcePlanId,
  });
}

class _ComputedCapturePlan {
  final String planId;
  final bool useGuided16;
  final double initialHeading;
  final List<_ComputedCaptureTarget> targets;
  final double? nominalCoveragePercent;
  final double? robustCoveragePercent;

  const _ComputedCapturePlan({
    required this.planId,
    required this.useGuided16,
    required this.initialHeading,
    this.targets = const [],
    this.nominalCoveragePercent,
    this.robustCoveragePercent,
  });
}

_ComputedCapturePlan? _computeCapturePlanInIsolate({
  required double horizontalFov,
  required double verticalFov,
  required double angularToleranceDegrees,
  required double initialHeading,
  required bool useGuided16,
}) {
  if (!useGuided16) {
    return _ComputedCapturePlan(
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
      sampleCount: 1024,
      minimumCoveragePercent: 99.5,
      minimumRobustCoveragePercent: 98,
    ),
  ).guided16(initialHeading: initialHeading);

  if (fixedPlan.valid) {
    return _ComputedCapturePlan(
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
      sampleCount: 1024,
      minimumCoveragePercent: 99.5,
      minimumRobustCoveragePercent: 98,
      minimumPairOverlap: 0.15,
      maximumPhotographs: 48,
      maximumCandidates: 480,
    ),
  ).findBest(initialHeading: initialHeading);

  adaptivePlan ??= SphericalCapturePlanner(
    SphericalCapturePlannerConfig(
      horizontalFovDegrees: horizontalFov,
      verticalFovDegrees: verticalFov,
      targetOverlap: 0.12,
      angularToleranceDegrees: angularToleranceDegrees,
      rollUncertaintyDegrees: 0,
      sampleCount: 1024,
      minimumCoveragePercent: 98.5,
      minimumRobustCoveragePercent: 95,
      minimumPairOverlap: 0.08,
      maximumPhotographs: 48,
      maximumCandidates: 480,
    ),
  ).findBest(initialHeading: initialHeading);

  if (adaptivePlan == null) {
    return null;
  }

  return _ComputedCapturePlan(
    planId: adaptivePlan.id,
    useGuided16: false,
    initialHeading: initialHeading,
    targets: [
      for (final target in adaptivePlan.targets)
        _ComputedCaptureTarget(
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

class SphereCaptureScreen extends StatefulWidget {
  final ValueChanged<SphereCaptureSession> onCompleted;
  final VoidCallback onCancelled;
  final SphereCameraBackendKind cameraBackend;
  final String? camera2CameraId;
  final SphereCameraOption? cameraOption;
  final SphereCaptureStabilityConfig stabilityConfig;
  final bool visualValidationEnabled;

  const SphereCaptureScreen({
    super.key,
    required this.onCompleted,
    required this.onCancelled,
    this.cameraBackend = SphereCameraBackendKind.cameraX,
    this.camera2CameraId,
    this.cameraOption,
    this.stabilityConfig = const SphereCaptureStabilityConfig(),
    this.visualValidationEnabled = kDebugMode,
  });

  @override
  State<SphereCaptureScreen> createState() => _SphereCaptureScreenState();
}

class _SphereCaptureScreenState extends State<SphereCaptureScreen> {
  // guided16 é o plano padrão do aplicativo e funciona diretamente com
  // `flutter run`.
  static const String _configuredPlan = 'guided16';
  SphereCameraBackend? _cameraBackend;

  final String _sessionId = SphereSessionStore.generateSessionId();
  final DateTime _sessionCreatedAt = DateTime.now();
  StreamSubscription<SphereOrientation>? _orientationSubscription;

  SphereOrientation? _orientation;
  SphereCaptureGuide? _guide;
  CameraOptics? _cameraOptics;
  double? _captureHorizontalFov;
  double? _captureVerticalFov;
  String? _orientationError;
  SphereCaptureTarget? _activeTarget;

  SphereOrientation? _previousSensorSample;
  final SphereOrientationHistory _orientationHistory =
      SphereOrientationHistory();
  SphereCaptureReadiness _captureReadiness = SphereCaptureReadiness.misaligned;

  int? _alignedSinceNanos;

  int _nextAllowedCaptureAtNanos = 0;

  static const int _captureCooldownNanos = 1500000000;

  DateTime _lastOrientationUpdate = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastCaptureBlockLog = DateTime.fromMillisecondsSinceEpoch(0);
  bool _isReverting = false;

  final List<SphereCapturedFrame> _frames = [];

  bool _isLoading = true;
  bool _isCapturing = false;
  bool _isFinishing = false;
  bool _isPlanningCapture = false;
  String _capturePlanId = 'fov';
  String? _finishingMessage;
  SphereVisualValidationReport? _visualValidationReport;
  SphereCaptureCoverageReport? _coverageReport;
  bool _visualValidationInProgress = false;

  String? _error;

  @override
  void initState() {
    super.initState();
    _initializeCamera();
    _startOrientationTracking();
  }

  Future<void> _loadCameraOptics(SphereCameraBackend backend) async {
    try {
      final optics = await backend.getOptics();

      if (!mounted) return;

      setState(() {
        _cameraOptics = optics;
      });
    } catch (error, stackTrace) {
      SphereLogger.error(
        'Erro ao consultar câmera',
        error: error,
        stackTrace: stackTrace,
        tag: 'Camera',
      );
    }
  }

  Future<void> _undoLastCapture() async {
    if (_frames.isEmpty || _isCapturing || _isReverting) {
      return;
    }

    final frame = _frames.last;

    setState(() {
      _isReverting = true;
    });

    try {
      // Remove a fotografia anterior do armazenamento.
      final file = File(frame.path);

      if (await file.exists()) {
        await file.delete();
      }

      if (!mounted) return;

      setState(() {
        _frames.removeLast();

        final targetId = frame.targetId;
        final guide = _guide;

        if (targetId != null && guide != null) {
          // Devolve o alvo para a lista de pendentes.
          guide.unmarkCaptured(targetId);

          // Recupera o alvo original.
          for (final target in guide.targets) {
            if (target.id == targetId) {
              _activeTarget = target;
              break;
            }
          }
        }

        // Reinicia a detecção de estabilidade.
        _alignedSinceNanos = null;

        // Libera uma nova captura.
        _nextAllowedCaptureAtNanos = 0;
      });

      SphereLogger.info(
        'Captura removida. Alvo restaurado: ${frame.targetId}',
        tag: 'Capture',
      );
    } catch (error, stackTrace) {
      SphereLogger.error(
        'Erro ao desfazer captura',
        error: error,
        stackTrace: stackTrace,
        tag: 'Capture',
      );

      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Não foi possível refazer a fotografia: $error'),
        ),
      );
    } finally {
      if (mounted) {
        setState(() {
          _isReverting = false;
        });
      }
    }
  }

  Widget _buildCameraGuideOverlay() {
    final backend = _cameraBackend;
    if (backend == null) return const SizedBox.shrink();

    return LayoutBuilder(
      builder: (context, constraints) {
        final guide = _guide;
        final orientation = _orientation;

        SphereTargetMatch? match;
        final projections =
            <
              ({SphereCaptureTarget target, SphereTargetProjection projection})
            >[];

        if (guide != null && orientation != null) {
          final direction = SphereCameraDirection.fromOrientation(orientation);

          match = _getCurrentTargetMatch(direction, orientation: orientation);

          for (final target in guide.targets) {
            if (guide.isCaptured(target.id)) continue;
            final targetProjection = SphereTargetProjection.project(
              target: target,
              orientation: orientation,
              horizontalFov:
                  _captureHorizontalFov ??
                  _cameraOptics?.estimatedHorizontalFovDeg ??
                  56.28,
              verticalFov:
                  _captureVerticalFov ??
                  _cameraOptics?.estimatedVerticalFovDeg ??
                  70.98,
            );
            if (targetProjection != null &&
                targetProjection.x >= -1 &&
                targetProjection.x <= 1 &&
                targetProjection.y >= -1 &&
                targetProjection.y <= 1) {
              projections.add((target: target, projection: targetProjection));
            }
          }
        }

        final width = constraints.maxWidth;
        final height = constraints.maxHeight;
        // guided16 usa um canvas preto. A câmera continua inicializada para
        // capturar, mas a prévia ao vivo não é renderizada.
        final imageRect = Offset.zero & ui.Size(width, height);
        final direction = orientation == null
            ? null
            : SphereCameraDirection.fromOrientation(orientation);
        final readiness = _captureReadiness;
        final targetReady = readiness == SphereCaptureReadiness.ready;
        final targetAligned =
            match != null &&
            match.errorDegrees <=
                widget.stabilityConfig.angularToleranceDegrees;
        final reticleColor = targetReady
            ? const Color(0xFF34D399)
            : targetAligned
            ? const Color(0xFFFBBF24)
            : Colors.white.withValues(alpha: 0.88);
        final bool rollNeedsFix =
            match != null &&
            match.errorDegrees <=
                widget.stabilityConfig.angularToleranceDegrees &&
            match.rollErrorDegrees != null &&
            match.target.rollToleranceDegrees != null &&
            match.rollErrorDegrees! > match.target.rollToleranceDegrees!;
        final bool activeVisible =
            match != null &&
            projections.any((item) => item.target.id == match!.target.id);

        final (IconData guideIcon, String guideMessage, Color pillBorder) =
            targetReady
            ? (
                Icons.check_circle_rounded,
                'Alinhado! Capturando…',
                const Color(0xFF34D399),
              )
            : readiness == SphereCaptureReadiness.moving
            ? (
                Icons.vibration_rounded,
                'Mantenha o celular firme',
                const Color(0xFFFBBF24),
              )
            : readiness == SphereCaptureReadiness.stabilizing
            ? (
                Icons.gps_fixed_rounded,
                'Estabilizando…',
                const Color(0xFFFBBF24),
              )
            : rollNeedsFix
            ? (
                Icons.screen_rotation_rounded,
                'Nivele o celular',
                const Color(0xFFFBBF24),
              )
            : !activeVisible
            ? (
                Icons.explore_rounded,
                'Gire até encontrar o alvo',
                Colors.white.withValues(alpha: 0.18),
              )
            : (
                Icons.adjust_rounded,
                'Centralize o círculo na mira',
                Colors.white.withValues(alpha: 0.22),
              );

        double? headingDelta;
        double? elevationDelta;
        if (match != null && direction != null && !targetAligned) {
          headingDelta =
              (match.target.heading - direction.heading + 540) % 360 - 180;
          elevationDelta = match.target.elevation - direction.elevation;
        }

        return Stack(
          fit: StackFit.expand,
          clipBehavior: Clip.hardEdge,
          children: [
            const ColoredBox(color: Color(0xFF050E14)),

            if (_frames.isNotEmpty)
              Positioned.fill(
                child: SphereIncrementalPreview(
                  frames: List.unmodifiable(_frames),
                  orientation: orientation,
                  horizontalFov: _captureHorizontalFov ?? 60,
                  verticalFov: _captureVerticalFov ?? 80,
                ),
              ),

            if (guide == null && !_isPlanningCapture)
              Center(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 32),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 84,
                        height: 84,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: const Color(0xFF0E2530),
                          border: Border.all(
                            color: const Color(0xFF7DE2D1).withValues(
                              alpha: 0.35,
                            ),
                            width: 1.5,
                          ),
                        ),
                        child: const Icon(
                          Icons.threesixty_rounded,
                          size: 42,
                          color: Color(0xFF7DE2D1),
                        ),
                      ),
                      const SizedBox(height: 20),
                      const Text(
                        'Pronto para captura 360°',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -0.2,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Mantenha o celular na vertical, perto do corpo, e gire no mesmo eixo seguindo os alvos.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.68),
                          fontSize: 14,
                          height: 1.4,
                        ),
                      ),
                    ],
                  ),
                ),
              ),

            if (guide != null) ...[
              // Mira circular animada no centro da tela.
              Positioned(
                left: imageRect.center.dx - 28,
                top: imageRect.center.dy - 28,
                child: IgnorePointer(
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 160),
                    curve: Curves.easeOut,
                    width: 56,
                    height: 56,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: reticleColor,
                        width: targetReady ? 3.2 : (targetAligned ? 2.6 : 2),
                      ),
                      boxShadow: [
                        if (targetReady || targetAligned)
                          BoxShadow(
                            color: reticleColor.withValues(alpha: 0.45),
                            blurRadius: 16,
                            spreadRadius: 1,
                          )
                        else
                          const BoxShadow(
                            color: Colors.black54,
                            blurRadius: 8,
                          ),
                      ],
                    ),
                    alignment: Alignment.center,
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 160),
                      width: targetReady ? 10 : 6,
                      height: targetReady ? 10 : 6,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: reticleColor,
                      ),
                    ),
                  ),
                ),
              ),

              for (final item in projections)
                Builder(
                  builder: (context) {
                    final isActive = item.target.id == match?.target.id;
                    final diameter = isActive ? 36.0 : 28.0;
                    final radius = diameter / 2;
                    final fillColor = isActive
                        ? (targetAligned
                              ? const Color(0xFF34D399)
                              : const Color(0xFFFBBF24))
                        : const Color(0xFF102430).withValues(alpha: 0.85);
                    final textColor = isActive
                        ? const Color(0xFF07151D)
                        : Colors.white;
                    return Positioned(
                      left:
                          imageRect.left +
                          (item.projection.x + 1) * imageRect.width / 2 -
                          radius,
                      top:
                          imageRect.top +
                          (item.projection.y + 1) * imageRect.height / 2 -
                          radius,
                      child: IgnorePointer(
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 160),
                          width: diameter,
                          height: diameter,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: fillColor,
                            border: Border.all(
                              color: isActive
                                  ? Colors.white
                                  : Colors.white.withValues(alpha: 0.55),
                              width: isActive ? 2.2 : 1.3,
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: isActive
                                    ? fillColor.withValues(alpha: 0.45)
                                    : Colors.black54,
                                blurRadius: isActive ? 12 : 6,
                              ),
                            ],
                          ),
                          alignment: Alignment.center,
                          child: Text(
                            '${guide.targets.indexOf(item.target) + 1}',
                            style: TextStyle(
                              color: textColor,
                              fontSize: isActive ? 13 : 11,
                              fontWeight: FontWeight.w800,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),

              if (match != null)
                Positioned(
                  top: 14,
                  left: 16,
                  right: 16,
                  child: IgnorePointer(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        AnimatedContainer(
                          duration: const Duration(milliseconds: 180),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 9,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xFF0B1C26).withValues(
                              alpha: 0.88,
                            ),
                            borderRadius: BorderRadius.circular(24),
                            border: Border.all(color: pillBorder, width: 1.2),
                            boxShadow: const [
                              BoxShadow(
                                color: Colors.black38,
                                blurRadius: 12,
                                offset: Offset(0, 4),
                              ),
                            ],
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                guideIcon,
                                size: 18,
                                color: targetReady
                                    ? const Color(0xFF34D399)
                                    : (targetAligned || rollNeedsFix)
                                    ? const Color(0xFFFBBF24)
                                    : const Color(0xFF7DE2D1),
                              ),
                              const SizedBox(width: 8),
                              Flexible(
                                child: Text(
                                  guideMessage,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: targetReady
                                        ? const Color(0xFF34D399)
                                        : Colors.white,
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (headingDelta != null && elevationDelta != null) ...[
                          const SizedBox(height: 6),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.58),
                              borderRadius: BorderRadius.circular(14),
                            ),
                            child: Text(
                              '${headingDelta >= 0 ? '→' : '←'} '
                              '${headingDelta.abs().toStringAsFixed(0)}°   '
                              '${elevationDelta >= 0 ? '↑' : '↓'} '
                              '${elevationDelta.abs().toStringAsFixed(0)}°',
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.82),
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
            ],
            if (guide != null)
              Positioned(
                bottom: 12,
                left: 12,
                right: 12,
                height: math.min(320.0, constraints.maxHeight * 0.48),
                child: SphereCoveragePanel(
                  guide: guide,
                  activeTargetId: _activeTarget?.id,
                  activeTargetAligned: targetAligned,
                ),
              ),
          ],
        );
      },
    );
  }

  double? _calculateAngularSpeed(
    SphereOrientation? previous,
    SphereOrientation current,
  ) {
    if (previous == null) return null;

    final deltaNanos = current.timestampNanos - previous.timestampNanos;

    if (deltaNanos <= 0 || deltaNanos > 300000000) {
      return null;
    }

    final dot =
        previous.w * current.w +
        previous.x * current.x +
        previous.y * current.y +
        previous.z * current.z;

    final normalizedDot = dot.abs().clamp(0.0, 1.0).toDouble();

    final angleRadians = 2 * math.acos(normalizedDot);

    final angleDegrees = angleRadians * 180 / math.pi;

    final deltaSeconds = deltaNanos / 1000000000.0;

    return angleDegrees / deltaSeconds;
  }

  void _processGuidedCapture(SphereOrientation orientation) {
    final previous = _previousSensorSample;

    _previousSensorSample = orientation;

    final guide = _guide;
    final target = _activeTarget;

    if (guide == null ||
        target == null ||
        guide.isComplete ||
        _isCapturing ||
        _isReverting) {
      _alignedSinceNanos = null;
      _captureReadiness = SphereCaptureReadiness.misaligned;
      if (guide != null) {
        _debugCaptureBlock('captura indisponível: alvo/estado ocupado');
      }
      return;
    }

    final direction = SphereCameraDirection.fromOrientation(orientation);

    final match = _getCurrentTargetMatch(direction, orientation: orientation);

    if (match == null) {
      _alignedSinceNanos = null;
      _captureReadiness = SphereCaptureReadiness.misaligned;
      _debugCaptureBlock(
        match == null
            ? 'nenhum alvo pendente'
            : match.errorDegrees > 5
            ? 'erro angular ${match.errorDegrees.toStringAsFixed(1)}°'
            : 'roll fora da tolerância',
      );
      return;
    }

    final directionAligned =
        match.errorDegrees <= widget.stabilityConfig.angularToleranceDegrees;
    final rollAligned =
        match.rollErrorDegrees == null ||
        match.target.rollToleranceDegrees == null ||
        match.rollErrorDegrees! <= match.target.rollToleranceDegrees!;
    if (!directionAligned || !rollAligned) {
      _alignedSinceNanos = null;
      _captureReadiness = SphereCaptureReadiness.misaligned;
      _debugCaptureBlock(
        !directionAligned
            ? 'erro de direção ${match.errorDegrees.toStringAsFixed(1)}°'
            : 'roll ${match.rollErrorDegrees!.toStringAsFixed(1)}° '
                  '(limite ${match.target.rollToleranceDegrees!.toStringAsFixed(1)}°)',
      );
      return;
    }

    final angularSpeed =
        orientation.angularVelocityDegreesPerSecond ??
        _calculateAngularSpeed(previous, orientation);

    if (angularSpeed == null ||
        angularSpeed >
            widget.stabilityConfig.maximumAngularSpeedDegreesPerSecond) {
      _alignedSinceNanos = null;
      _captureReadiness = SphereCaptureReadiness.moving;
      _debugCaptureBlock(
        angularSpeed == null
            ? 'sem intervalo válido entre amostras do sensor'
            : 'movimento ${angularSpeed.toStringAsFixed(1)}°/s',
      );
      return;
    }

    final now = orientation.timestampNanos;

    if (now < _nextAllowedCaptureAtNanos) {
      _alignedSinceNanos = null;
      _captureReadiness = SphereCaptureReadiness.moving;
      _debugCaptureBlock('cooldown ativo');
      return;
    }

    _alignedSinceNanos ??= now;

    final stableDuration = now - _alignedSinceNanos!;

    final requiredStableNanos =
        widget.stabilityConfig.requiredStableDuration.inMicroseconds * 1000;
    if (stableDuration < requiredStableNanos) {
      _captureReadiness = SphereCaptureReadiness.stabilizing;
      _debugCaptureBlock(
        'estabilidade ${stableDuration ~/ 1000000}ms/${requiredStableNanos ~/ 1000000}ms',
      );
      return;
    }

    // Impede que o mesmo alvo provoque múltiplos disparos.
    _alignedSinceNanos = null;
    _captureReadiness = SphereCaptureReadiness.ready;

    _nextAllowedCaptureAtNanos = now + _captureCooldownNanos;

    _capturePhoto(target: target, pose: orientation);
  }

  void _debugCaptureBlock(String reason) {
    if (!kDebugMode) return;
    final now = DateTime.now();
    if (now.difference(_lastCaptureBlockLog).inMilliseconds < 500) return;
    _lastCaptureBlockLog = now;
    SphereLogger.debug('Captura aguardando: $reason', tag: 'Capture');
  }

  Future<void> _startGuidedCapture() async {
    if (_isPlanningCapture) return;
    setState(() => _isPlanningCapture = true);
    try {
      await _prepareGuidedCapture();
    } finally {
      if (mounted) setState(() => _isPlanningCapture = false);
    }
  }

  Future<void> _prepareGuidedCapture() async {
    final orientation = _orientation;
    final optics = _cameraOptics;

    if (orientation == null || _frames.isNotEmpty) {
      return;
    }

    if (optics == null ||
        optics.estimatedHorizontalFovDeg == null ||
        optics.estimatedVerticalFovDeg == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Não foi possível obter a calibração da câmera.'),
        ),
      );
      return;
    }

    // Esta versão da captura foi calibrada
    // inicialmente para uso em retrato.
    if (MediaQuery.orientationOf(context) != Orientation.portrait) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Utilize o celular na vertical para esta captura.'),
        ),
      );
      return;
    }

    final sensorQuarterTurns =
        ((optics.sensorOrientationDeg ?? 0) / 90).round() % 4;
    final swapsFovAxes = sensorQuarterTurns.isOdd;
    final rawHorizontalFov = swapsFovAxes
        ? optics.estimatedVerticalFovDeg!
        : optics.estimatedHorizontalFovDeg!;
    final rawVerticalFov = swapsFovAxes
        ? optics.estimatedHorizontalFovDeg!
        : optics.estimatedVerticalFovDeg!;
    var effectiveGeometry = CameraGeometry(
      horizontalFovDegrees: rawHorizontalFov,
      verticalFovDegrees: rawVerticalFov,
    );
    final backend = _cameraBackend;
    if (backend != null && backend.isInitialized) {
      try {
        final displayed = backend
            .previewGeometry(screenQuarterTurns: 0)
            .displayedSize;
        if (displayed.width > 0 && displayed.height > 0) {
          effectiveGeometry = effectiveGeometry.croppedToAspect(
            displayed.width / displayed.height,
          );
        }
      } catch (_) {
        // Mantém o FOV do sensor caso o preview ainda não informe dimensões.
      }
    }
    final horizontalFov = effectiveGeometry.horizontalFovDegrees;
    final verticalFov = effectiveGeometry.verticalFovDegrees;
    _captureHorizontalFov = horizontalFov;
    _captureVerticalFov = verticalFov;

    final direction = SphereCameraDirection.fromOrientation(orientation);
    final useGuided16 = _configuredPlan == 'guided16';
    final angularTolerance = widget.stabilityConfig.angularToleranceDegrees;

    final computed = await Isolate.run(
      () => _computeCapturePlanInIsolate(
        horizontalFov: horizontalFov,
        verticalFov: verticalFov,
        angularToleranceDegrees: angularTolerance,
        initialHeading: direction.heading,
        useGuided16: useGuided16,
      ),
    );

    if (!mounted) return;

    if (computed == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Não encontrei um plano completo de até 48 fotos para esta lente. '
            'Tente usar a ultrawide.',
          ),
        ),
      );
      return;
    }

    late final SphereCaptureGuide guide;
    final selectedPlanId = computed.planId;

    if (computed.useGuided16) {
      guide = SphereCaptureGuide.fromGuided16(
        initialHeading: computed.initialHeading,
      );
    } else if (computed.targets.isNotEmpty) {
      guide = SphereCaptureGuide.fromTargets([
        for (final target in computed.targets)
          SphereCaptureTarget(
            id: target.id,
            heading: target.heading,
            elevation: target.elevation,
            sourcePlanId: target.sourcePlanId,
          ),
      ]);

      if (computed.nominalCoveragePercent != null &&
          computed.robustCoveragePercent != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Plano otimizado: ${guide.targets.length} fotos, '
              'cobertura estimada de '
              '${computed.nominalCoveragePercent!.toStringAsFixed(1)}% '
              '(robusta: '
              '${computed.robustCoveragePercent!.toStringAsFixed(1)}%).',
            ),
          ),
        );
      }
    } else {
      guide = SphereCaptureGuide.fromStructured16(
        initialHeading: computed.initialHeading,
      );
    }

    if (kDebugMode) {
      SphereLogger.info(
        'Plano $selectedPlanId; ${guide.targets.length} fotos; '
        'FOV ${horizontalFov.toStringAsFixed(2)}° x '
        '${verticalFov.toStringAsFixed(2)}°',
        tag: 'Planner',
      );
    }

    setState(() {
      _guide = guide;
      _activeTarget = guide
          .nearest(direction, orientation: orientation)
          ?.target;
      _capturePlanId = selectedPlanId;
      _alignedSinceNanos = null;
      _captureReadiness = SphereCaptureReadiness.misaligned;
      _nextAllowedCaptureAtNanos = 0;
    });
  }

  SphereTargetMatch? _getCurrentTargetMatch(
    SphereCameraDirection direction, {
    SphereOrientation? orientation,
  }) {
    final target = _activeTarget;

    if (target == null) return null;

    final rollError = orientation == null || target.orientation == null
        ? null
        : _rollDifferenceDegrees(target.orientation!, orientation);
    return SphereTargetMatch(
      target: target,
      errorDegrees: direction.angularDistanceTo(target),
      rollErrorDegrees: rollError,
    );
  }

  double _rollDifferenceDegrees(
    SphereOrientation expected,
    SphereOrientation actual,
  ) {
    final relative = _multiply(
      _inverse(_normalize(expected)),
      _normalize(actual),
    );
    final roll = 2 * math.atan2(relative.z.abs(), relative.w.abs());
    return (roll * 180 / math.pi).clamp(0.0, 180.0).toDouble();
  }

  SphereOrientation _normalize(SphereOrientation value) {
    final norm = math.sqrt(
      value.w * value.w +
          value.x * value.x +
          value.y * value.y +
          value.z * value.z,
    );
    return SphereOrientation(
      w: value.w / norm,
      x: value.x / norm,
      y: value.y / norm,
      z: value.z / norm,
      timestampNanos: value.timestampNanos,
    );
  }

  SphereOrientation _inverse(SphereOrientation value) => SphereOrientation(
    w: value.w,
    x: -value.x,
    y: -value.y,
    z: -value.z,
    timestampNanos: value.timestampNanos,
  );

  SphereOrientation _multiply(SphereOrientation a, SphereOrientation b) =>
      SphereOrientation(
        w: a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
        x: a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
        y: a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
        z: a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w,
        timestampNanos: b.timestampNanos,
      );

  Widget _buildLoadingOverlay({
    required String title,
    required String subtitle,
  }) {
    return Positioned.fill(
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: 8, sigmaY: 8),
        child: ColoredBox(
          color: const Color(0xFF050E14).withValues(alpha: 0.72),
          child: Center(
            child: Container(
              margin: const EdgeInsets.symmetric(horizontal: 32),
              padding: const EdgeInsets.fromLTRB(24, 26, 24, 24),
              decoration: BoxDecoration(
                color: const Color(0xFF102430),
                borderRadius: BorderRadius.circular(24),
                border: Border.all(
                  color: const Color(0xFF7DE2D1).withValues(alpha: 0.28),
                ),
                boxShadow: const [
                  BoxShadow(
                    color: Colors.black54,
                    blurRadius: 24,
                    offset: Offset(0, 12),
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SizedBox(
                    width: 40,
                    height: 40,
                    child: CircularProgressIndicator(
                      strokeWidth: 3.2,
                      color: Color(0xFF7DE2D1),
                    ),
                  ),
                  const SizedBox(height: 18),
                  Text(
                    title,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    subtitle,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.72),
                      fontSize: 13.5,
                      height: 1.4,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBottomDock() {
    final guide = _guide;
    final orientation = _orientation;
    final allCaptured =
        guide != null && guide.capturedCount >= guide.totalCount;
    final progress = guide != null && guide.totalCount > 0
        ? (guide.capturedCount / guide.totalCount).clamp(0.0, 1.0)
        : 0.0;

    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF0E212B),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(
          top: BorderSide(color: Colors.white.withValues(alpha: 0.08)),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 12, 18, 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_orientationError != null) ...[
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFF471A21),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(
                      color: const Color(0xFFFF9B9B).withValues(alpha: 0.4),
                    ),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.sensors_off_rounded,
                        color: Color(0xFFFF9B9B),
                        size: 18,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'Sensor indisponível: $_orientationError',
                          style: const TextStyle(
                            color: Color(0xFFFFD1D1),
                            fontSize: 12.5,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],

              if (guide == null) ...[
                SizedBox(
                  width: double.infinity,
                  height: 54,
                  child: FilledButton.icon(
                    onPressed: orientation == null || _isPlanningCapture
                        ? null
                        : _startGuidedCapture,
                    icon: const Icon(Icons.explore_rounded, size: 22),
                    label: Text(
                      orientation == null
                          ? 'Calibrando sensores…'
                          : 'Iniciar captura 360°',
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    style: FilledButton.styleFrom(
                      backgroundColor: const Color(0xFF087E8B),
                      foregroundColor: Colors.white,
                      disabledBackgroundColor: const Color(0xFF1B3A47),
                      disabledForegroundColor: Colors.white54,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(16),
                      ),
                    ),
                  ),
                ),
                if (_orientationError != null) ...[
                  const SizedBox(height: 10),
                  SizedBox(
                    width: double.infinity,
                    height: 46,
                    child: OutlinedButton.icon(
                      onPressed: _isCapturing ? null : () => _capturePhoto(),
                      icon: const Icon(Icons.camera_alt_rounded, size: 19),
                      label: const Text('Capturar foto manualmente'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.white,
                        side: BorderSide(
                          color: Colors.white.withValues(alpha: 0.2),
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                    ),
                  ),
                ],
              ] else ...[
                ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: progress,
                    minHeight: 5,
                    backgroundColor: const Color(0xFF1C3644),
                    valueColor: AlwaysStoppedAnimation<Color>(
                      allCaptured
                          ? const Color(0xFF34D399)
                          : const Color(0xFF7DE2D1),
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    // Botão compacto de refazer última foto
                    SizedBox(
                      height: 48,
                      child: OutlinedButton.icon(
                        onPressed:
                            _frames.isEmpty || _isCapturing || _isReverting
                            ? null
                            : _undoLastCapture,
                        icon: const Icon(Icons.undo_rounded, size: 19),
                        label: const Text('Refazer'),
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white,
                          disabledForegroundColor: Colors.white30,
                          side: BorderSide(
                            color: Colors.white.withValues(alpha: 0.18),
                          ),
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),

                    // Centro: indicador de captura automática ou botão concluir
                    Expanded(
                      child: allCaptured
                          ? SizedBox(
                              height: 48,
                              child: FilledButton.icon(
                                onPressed:
                                    _isCapturing ||
                                        _isReverting ||
                                        _isFinishing
                                    ? null
                                    : _completeCapture,
                                icon: const Icon(
                                  Icons.check_circle_rounded,
                                  size: 20,
                                ),
                                label: const Text(
                                  'Concluir',
                                  style: TextStyle(fontWeight: FontWeight.w700),
                                ),
                                style: FilledButton.styleFrom(
                                  backgroundColor: const Color(0xFF34D399),
                                  foregroundColor: const Color(0xFF07151D),
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(14),
                                  ),
                                ),
                              ),
                            )
                          : _orientationError != null
                          ? SizedBox(
                              height: 48,
                              child: FilledButton.icon(
                                onPressed: _isCapturing
                                    ? null
                                    : () => _capturePhoto(),
                                icon: const Icon(Icons.camera_alt_rounded),
                                label: const Text('Capturar'),
                                style: FilledButton.styleFrom(
                                  backgroundColor: const Color(0xFF087E8B),
                                  foregroundColor: Colors.white,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(14),
                                  ),
                                ),
                              ),
                            )
                          : Container(
                              height: 48,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                              ),
                              decoration: BoxDecoration(
                                color: const Color(0xFF142E3B),
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(
                                  color: _isCapturing
                                      ? const Color(0xFF7DE2D1)
                                      : Colors.white.withValues(alpha: 0.08),
                                ),
                              ),
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  if (_isCapturing) ...[
                                    const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2.2,
                                        color: Color(0xFF7DE2D1),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    const Text(
                                      'Capturando…',
                                      style: TextStyle(
                                        color: Color(0xFF7DE2D1),
                                        fontWeight: FontWeight.w600,
                                        fontSize: 13.5,
                                      ),
                                    ),
                                  ] else ...[
                                    Icon(
                                      Icons.auto_awesome_rounded,
                                      size: 16,
                                      color: const Color(
                                        0xFF7DE2D1,
                                      ).withValues(alpha: 0.9),
                                    ),
                                    const SizedBox(width: 6),
                                    Flexible(
                                      child: Text(
                                        'Auto-captura ativa',
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: Colors.white.withValues(
                                            alpha: 0.85,
                                          ),
                                          fontWeight: FontWeight.w600,
                                          fontSize: 13,
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                    ),
                    const SizedBox(width: 12),

                    // Direita: contador tabular de fotos
                    Container(
                      height: 48,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      decoration: BoxDecoration(
                        color: const Color(0xFF142E3B),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      alignment: Alignment.center,
                      child: RichText(
                        text: TextSpan(
                          children: [
                            TextSpan(
                              text: '${_frames.length}',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 16,
                                fontWeight: FontWeight.w800,
                                fontFeatures: [FontFeature.tabularFigures()],
                              ),
                            ),
                            TextSpan(
                              text: '/${guide.totalCount}',
                              style: TextStyle(
                                color: Colors.white.withValues(alpha: 0.58),
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),

                if (_coverageReport != null ||
                    _visualValidationInProgress ||
                    _visualValidationReport != null) ...[
                  const SizedBox(height: 8),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (_coverageReport != null)
                        Text(
                          'Cobertura ${_coverageReport!.coveragePercent.toStringAsFixed(0)}%',
                          style: TextStyle(
                            color: _coverageReport!.uncoveredPercent > 0
                                ? const Color(0xFFFBBF24)
                                : const Color(0xFF34D399),
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      if (_coverageReport != null &&
                          (_visualValidationInProgress ||
                              _visualValidationReport != null))
                        Text(
                          '  ·  ',
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.35),
                            fontSize: 11.5,
                          ),
                        ),
                      if (_visualValidationInProgress)
                        Text(
                          'Validando sobreposição…',
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.65),
                            fontSize: 11.5,
                          ),
                        )
                      else if (_visualValidationReport != null)
                        Text(
                          switch (_visualValidationReport!.status) {
                            SphereVisualValidationStatus.compatible =>
                              'Sobreposição OK',
                            SphereVisualValidationStatus
                                .potentialMisalignment =>
                              'Possível desalinhamento',
                            SphereVisualValidationStatus.inconclusive =>
                              'Sobreposição inconclusiva',
                          },
                          style: TextStyle(
                            color: switch (_visualValidationReport!.status) {
                              SphereVisualValidationStatus.compatible =>
                                const Color(0xFF34D399),
                              SphereVisualValidationStatus
                                  .potentialMisalignment =>
                                const Color(0xFFFBBF24),
                              SphereVisualValidationStatus.inconclusive =>
                                Colors.white60,
                            },
                            fontSize: 11.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                    ],
                  ),
                ],
              ],
            ],
          ),
        ),
      ),
    );
  }

  void _startOrientationTracking() {
    final service = SphereOrientationService();

    _orientationSubscription = service.watch().listen(
      (orientation) {
        if (!mounted) return;

        _orientation = orientation;
        _orientationHistory.add(orientation);

        // Processa cada amostra recebida.
        _processGuidedCapture(orientation);

        final now = DateTime.now();

        if (now.difference(_lastOrientationUpdate) <
            const Duration(milliseconds: 100)) {
          return;
        }

        _lastOrientationUpdate = now;

        setState(() {
          _orientationError = null;
        });
      },
      onError: (Object error, StackTrace stackTrace) {
        SphereLogger.error(
          'Erro no sensor de orientação',
          error: error,
          stackTrace: stackTrace,
          tag: 'Sensor',
        );

        if (!mounted) return;

        _alignedSinceNanos = null;

        setState(() {
          _orientationError = error.toString();
        });
      },
    );
  }

  Future<void> _initializeCamera() async {
    SphereCameraBackend? backend;
    try {
      final option = widget.cameraOption;
      final backendKind = option?.backend ?? widget.cameraBackend;
      final cameraId = option?.id ?? widget.camera2CameraId;

      backend = switch (backendKind) {
        SphereCameraBackendKind.cameraX => FlutterCameraBackend(),
        SphereCameraBackendKind.camera2 => Camera2Backend(
          cameraId: cameraId ?? '',
        ),
      };

      await backend.initialize();

      if (!mounted) {
        await backend.dispose();
        return;
      }

      _cameraBackend = backend;

      setState(() {
        _isLoading = false;
      });

      unawaited(_loadCameraOptics(backend));
    } catch (error) {
      await backend?.dispose();
      if (!mounted) return;

      setState(() {
        _isLoading = false;
        _error = error.toString();
      });
    }
  }

  Future<void> _capturePhoto({
    SphereCaptureTarget? target,
    SphereOrientation? pose,
  }) async {
    final backend = _cameraBackend;

    if (backend == null ||
        !backend.isInitialized ||
        _isCapturing ||
        _isReverting) {
      return;
    }

    setState(() {
      _isCapturing = true;
    });

    try {
      final captureRequestedAt = DateTime.now();

      final picture = await backend.capture();
      final syncSelection = _selectOrientationForPicture(
        picture.sensorTimestamp,
        picture.sensorTimestampSource,
        fallback: pose,
      );
      final capturedPose = syncSelection?.orientation ?? pose;
      if (kDebugMode) {
        SphereLogger.debug(
          'método=${syncSelection?.method ?? 'none'} '
          'confiável=${syncSelection?.reliable ?? false} '
          'deltaNs=${syncSelection?.deltaNanos ?? 'n/a'} '
          'cameraTs=${picture.sensorTimestamp ?? 'n/a'} '
          'source=${picture.sensorTimestampSource ?? 'n/a'}',
          tag: 'Sync',
        );
      }

      final sessionDirectory = await const SphereSessionStore()
          .sessionDirectory(_sessionId);

      final imageNumber = _frames.length + 1;

      final imagePath = '${sessionDirectory.path}/frame_$imageNumber.jpg';

      final savedImage = await File(picture.path).copy(imagePath);

      if (_frames.isEmpty) {
        final imageInfo = ImageSizeGetter.getSizeResult(FileInput(savedImage));

        final size = imageInfo.size;

        final displayWidth = size.needRotate ? size.height : size.width;

        final displayHeight = size.needRotate ? size.width : size.height;

        SphereLogger.debug(
          'JPEG armazenado: ${size.width}x${size.height} '
          '(EXIF: ${displayWidth}x$displayHeight)',
          tag: 'Capture',
        );
      }

      if (!mounted) return;

      setState(() {
        _frames.add(
          SphereCapturedFrame(
            path: savedImage.path,
            capturedAt: captureRequestedAt,
            targetId: target?.id,
            orientation: capturedPose,
            cameraId: backend.cameraId,
            imageWidth: picture.width,
            imageHeight: picture.height,
            sensorTimestamp: picture.sensorTimestamp,
            sensorTimestampSource: picture.sensorTimestampSource,
            effectiveDistortionCorrectionMode:
                picture.effectiveDistortionCorrectionMode,
            orientationTimestampNanos: syncSelection?.orientationTimestampNanos,
            orientationDeltaNanos: syncSelection?.deltaNanos,
            orientationSyncMethod: syncSelection?.method ?? 'trigger_fallback',
            orientationSyncReliable: syncSelection?.reliable ?? false,
          ),
        );

        if (target != null && _guide != null) {
          // Registra o alvo apenas após salvar a fotografia.
          _guide!.markCaptured(target.id);

          final currentOrientation = _orientation ?? pose;

          if (currentOrientation != null) {
            final direction = SphereCameraDirection.fromOrientation(
              currentOrientation,
            );

            // Seleciona o próximo alvo disponível.
            _activeTarget = _guide!
                .nearest(direction, orientation: currentOrientation)
                ?.target;
          } else {
            _activeTarget = null;
          }
        }
      });

      SphereLogger.info(
        'Foto salva: ${savedImage.path} '
        '(${_guide?.capturedCount}/${_guide?.totalCount})',
        tag: 'Capture',
      );

      // Recalcula a cobertura com as poses realmente sincronizadas.
      _updateCoverageReport();

      // A análise é experimental, não bloqueia o próximo alvo e roda no
      // executor nativo. A captura e seus metadados permanecem inalterados.
      if (widget.visualValidationEnabled && kDebugMode && _frames.length > 1) {
        unawaited(_validateVisualOverlap());
      }
    } catch (error, stackTrace) {
      SphereLogger.error(
        'Erro ao capturar foto',
        error: error,
        stackTrace: stackTrace,
        tag: 'Capture',
      );
      if (!mounted) return;

      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Erro ao capturar: $error')));
    } finally {
      _alignedSinceNanos = null;

      if (mounted) {
        setState(() {
          _isCapturing = false;
        });
      }
    }
  }

  Future<void> _validateVisualOverlap() async {
    if (_visualValidationInProgress || _frames.length < 2) return;
    final horizontalFov = _captureHorizontalFov;
    final verticalFov = _captureVerticalFov;
    if (horizontalFov == null || verticalFov == null) return;

    final frameSnapshot = List<SphereCapturedFrame>.of(_frames);
    final directory = await const SphereSessionStore().sessionDirectoryPath(
      _sessionId,
    );
    if (!mounted) return;
    setState(() => _visualValidationInProgress = true);

    try {
      final report = await SphereCaptureVisualValidationService().validate(
        sessionDirectory: directory,
        frameId: 'frame_${frameSnapshot.length}',
        horizontalFov: horizontalFov,
        verticalFov: verticalFov,
        frames: [
          for (var index = 0; index < frameSnapshot.length; index++)
            {
              'frameId': 'frame_${index + 1}',
              'path': frameSnapshot[index].path,
              'orientation': frameSnapshot[index].orientation == null
                  ? null
                  : {
                      'w': frameSnapshot[index].orientation!.w,
                      'x': frameSnapshot[index].orientation!.x,
                      'y': frameSnapshot[index].orientation!.y,
                      'z': frameSnapshot[index].orientation!.z,
                    },
            },
        ],
      );
      if (mounted) setState(() => _visualValidationReport = report);
      if (kDebugMode) {
        SphereLogger.debug(
          '${report.frameId}: ${report.status.name} '
          '(${report.pairs.length} pares, ${report.elapsedMilliseconds} ms)',
          tag: 'VisualValidation',
        );
      }
    } catch (error, stackTrace) {
      SphereLogger.error(
        'Validação visual inconclusiva',
        error: error,
        stackTrace: stackTrace,
        tag: 'VisualValidation',
      );
    } finally {
      if (mounted) setState(() => _visualValidationInProgress = false);
    }
  }

  void _updateCoverageReport() {
    final guide = _guide;
    final horizontalFov = _captureHorizontalFov;
    final verticalFov = _captureVerticalFov;
    if (guide == null || horizontalFov == null || verticalFov == null) return;
    try {
      final report = SphereCaptureCoverageReport.calculate(
        guide: guide,
        frames: List<SphereCapturedFrame>.of(_frames),
        horizontalFov: horizontalFov,
        verticalFov: verticalFov,
        sampleCount: 512,
      );
      if (mounted) setState(() => _coverageReport = report);
    } catch (error) {
      SphereLogger.warning(
        'Atualização de cobertura indisponível: $error',
        tag: 'Coverage',
      );
    }
  }

  SphereOrientationSelection? _selectOrientationForPicture(
    int? exposureTimestampNanos,
    int? timestampSource, {
    required SphereOrientation? fallback,
  }) {
    // Camera2 SENSOR_INFO_TIMESTAMP_SOURCE_REALTIME = 1. SensorEvent.timestamp
    // também usa a base monotônica do Android nesse caso. Com UNKNOWN (0) ou
    // CameraX sem timestamp de exposição, não correlacionamos relógios.
    if (timestampSource != 1 || exposureTimestampNanos == null) {
      return fallback == null
          ? null
          : SphereOrientationSelection(
              orientation: fallback,
              orientationTimestampNanos: fallback.timestampNanos,
              deltaNanos: 0,
              method: 'trigger_fallback',
              reliable: false,
            );
    }
    return _orientationHistory.select(exposureTimestampNanos);
  }

  Future<void> _completeCapture() async {
    if (_frames.isEmpty || _isCapturing || _isFinishing) return;

    setState(() {
      _isFinishing = true;
      _finishingMessage = 'Salvando a sessão…';
    });
    final session = SphereCaptureSession(
      id: _sessionId,
      frames: _frames,
      createdAt: _sessionCreatedAt,
      horizontalFov: _captureHorizontalFov,
      verticalFov: _captureVerticalFov,
      sensorOrientation: _cameraOptics?.sensorOrientationDeg,
      cameraId: _cameraBackend?.cameraId,
      capturePlanId: _capturePlanId,
      cameraCalibration: _cameraOptics?.toCalibration(
        jpegWidth: _frames.first.imageWidth,
        jpegHeight: _frames.first.imageHeight,
        effectiveDistortionCorrectionMode:
            _frames.first.effectiveDistortionCorrectionMode,
      ),
    );

    try {
      const store = SphereSessionStore();
      await store.saveSession(session);
      if (mounted) {
        setState(() => _finishingMessage = 'Gerando o panorama…');
      }
      final calibration = session.cameraCalibration;
      if (calibration != null) {
        await store.saveCalibrationReport(session.id, calibration);
        if (kDebugMode) {
          SphereLogger.debug(
            'Relatório salvo; status=${calibration.status} '
            'intrinsics=${calibration.intrinsicCalibration.length} '
            'distortion=${calibration.distortion?.length ?? 0} '
            'correction=${calibration.distortionCorrectionMode}',
            tag: 'Calibration',
          );
        }
      }
      await _generatePanorama(store, session.id);
      _debugStructured16Report();
      if (!mounted) return;
      widget.onCompleted(session);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _isFinishing = false;
        _finishingMessage = null;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Não foi possível salvar a sessão: $error')),
      );
    }
  }

  Future<void> _generatePanorama(
    SphereSessionStore store,
    String sessionId,
  ) async {
    StreamSubscription<Map<String, dynamic>>? progressSubscription;
    try {
      final directory = await store.sessionDirectoryPath(sessionId);
      final panoramaService = SpherePanoramaService();
      if (Platform.isIOS) {
        progressSubscription = panoramaService.progressEvents.listen((event) {
          if (!mounted) return;
          final stage = event['stage'] as String? ?? 'Processando';
          final fraction = (event['progress'] as num?)?.toDouble();
          final percent = fraction == null
              ? ''
              : ' ${(fraction * 100).round()}%';
          setState(() => _finishingMessage = '$stage$percent');
        });
      }
      final result = await panoramaService.generate(
        sessionDirectory: directory,
        strategy: 'KOTLIN_REFERENCE_PDI',
        poseRefinement: 'VISUAL_REFINEMENT',
      );
      SphereLogger.info(
        'Gerada: ${result.path} (${result.width}x${result.height}, '
        '${result.coveragePercent.toStringAsFixed(2)}% projetado)',
        tag: 'Panorama',
      );
      for (final warning in result.warnings) {
        SphereLogger.warning(warning, tag: 'Panorama');
      }
    } catch (error, stackTrace) {
      // A sessão já foi salva; falha no processamento não pode impedir o
      // retorno à galeria nem apagar os JPEGs originais.
      SphereLogger.error(
        'Geração indisponível',
        error: error,
        stackTrace: stackTrace,
        tag: 'Panorama',
      );
    } finally {
      await progressSubscription?.cancel();
    }
  }

  void _cancelCapture() {
    // Mesmo ao sair pelo cancelar, uma sessão experimental já iniciada deve
    // deixar o diagnóstico disponível em debug. O cancelamento continua sem
    // criar uma nova sessão persistida.
    _debugStructured16Report();
    widget.onCancelled();
  }

  void _debugStructured16Report() {
    if (!kDebugMode || _guide == null || _frames.isEmpty) return;

    final optics = _cameraOptics;
    final guide = _guide;
    if (guide == null) {
      SphereLogger.warning(
        'Relatório indisponível: guia não inicializado.',
        tag: 'Coverage',
      );
      return;
    }
    if (optics == null) {
      SphereLogger.warning(
        'Relatório indisponível: óptica não carregada.',
        tag: 'Coverage',
      );
      return;
    }

    final horizontalFov = _captureHorizontalFov;
    final verticalFov = _captureVerticalFov;
    if (horizontalFov == null || verticalFov == null) {
      SphereLogger.warning(
        'Relatório indisponível: FOV não informado.',
        tag: 'Coverage',
      );
      return;
    }

    try {
      final report = SphereCaptureCoverageReport.calculate(
        guide: guide,
        frames: _frames,
        horizontalFov: horizontalFov,
        verticalFov: verticalFov,
      );
      SphereLogger.info(
        'Fotos: ${report.capturedPhotoCount}/${report.plannedPhotoCount} | '
        'FOV: ${report.horizontalFov.toStringAsFixed(2)}° x '
        '${report.verticalFov.toStringAsFixed(2)}° | '
        'Planejada: ${report.plannedCoveragePercent.toStringAsFixed(2)}% | '
        'Estimada: ${report.coveragePercent.toStringAsFixed(2)}% | '
        'Sobreposição: ${report.overlapPercent.toStringAsFixed(2)}% | '
        'Descoberta: ${report.uncoveredPercent.toStringAsFixed(2)}% | '
        'Componentes: ${report.connectedComponents} | '
        'Isoladas: ${report.isolatedPhotos}',
        tag: 'Coverage',
      );
    } catch (error, stackTrace) {
      SphereLogger.error(
        'Erro ao gerar relatório de cobertura',
        error: error,
        stackTrace: stackTrace,
        tag: 'Coverage',
      );
    }
  }

  @override
  void dispose() {
    final backend = _cameraBackend;
    if (backend != null) unawaited(backend.dispose());
    _orientationSubscription?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final lensSubtitle = widget.cameraOption?.label ?? 'Panorâmica guiada';
    final canFinish =
        !_isCapturing && !_isReverting && !_isFinishing && _frames.isNotEmpty;

    return Scaffold(
      backgroundColor: const Color(0xFF07151D),
      appBar: AppBar(
        backgroundColor: const Color(0xFF07151D),
        foregroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        titleSpacing: 4,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Captura 360°',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                letterSpacing: -0.2,
              ),
            ),
            Text(
              lensSubtitle,
              style: TextStyle(
                fontSize: 12,
                color: Colors.white.withValues(alpha: 0.65),
              ),
            ),
          ],
        ),
        leading: IconButton(
          icon: const Icon(Icons.close_rounded),
          tooltip: 'Cancelar',
          onPressed: _isFinishing || _isPlanningCapture ? null : _cancelCapture,
        ),
        actions: [
          if (_frames.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: FilledButton(
                onPressed: canFinish ? _completeCapture : null,
                style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF087E8B),
                  foregroundColor: Colors.white,
                  disabledBackgroundColor: const Color(0xFF1A3A47),
                  disabledForegroundColor: Colors.white54,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 8,
                  ),
                  minimumSize: const ui.Size(0, 36),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(18),
                  ),
                ),
                child: const Text(
                  'Finalizar',
                  style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700),
                ),
              ),
            ),
        ],
      ),
      body: Stack(
        children: [
          _buildBody(),
          if (_isPlanningCapture)
            _buildLoadingOverlay(
              title: 'Preparando captura 360°',
              subtitle:
                  'Calculando campo de visão e distribuindo os alvos ideais para esta câmera…',
            ),
          if (_isFinishing)
            _buildLoadingOverlay(
              title: _finishingMessage ?? 'Finalizando captura…',
              subtitle: 'Organizando as fotos da sessão.',
            ),
        ],
      ),
    );
  }

  Widget _buildBody() {
    if (_isLoading) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(
              width: 36,
              height: 36,
              child: CircularProgressIndicator(
                strokeWidth: 3,
                color: Color(0xFF7DE2D1),
              ),
            ),
            const SizedBox(height: 14),
            Text(
              'Inicializando câmera…',
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.78),
                fontSize: 14,
              ),
            ),
          ],
        ),
      );
    }

    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.videocam_off_rounded,
                size: 44,
                color: Color(0xFFFF9B9B),
              ),
              const SizedBox(height: 12),
              Text(
                'Erro ao inicializar a câmera:\n$_error',
                style: const TextStyle(color: Colors.white),
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      );
    }

    if (_cameraBackend == null) {
      return const Center(
        child: CircularProgressIndicator(color: Color(0xFF7DE2D1)),
      );
    }

    return Column(
      children: [
        Expanded(child: _buildCameraGuideOverlay()),
        _buildBottomDock(),
      ],
    );
  }
}
