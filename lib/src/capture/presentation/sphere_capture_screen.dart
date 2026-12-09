import 'dart:io';
import 'dart:async';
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
import '../planning/spherical_capture_planner.dart';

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
      debugPrint('[Sphere360] Erro ao consultar câmera: $error');

      debugPrintStack(stackTrace: stackTrace);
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

      debugPrint(
        '[Sphere360] Captura removida. '
        'Alvo restaurado: ${frame.targetId}',
      );
    } catch (error) {
      debugPrint('[Sphere360] Erro ao desfazer captura: $error');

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
        final readiness = _captureReadiness;
        final targetReady = readiness == SphereCaptureReadiness.ready;
        final targetAligned =
            match != null &&
            match.errorDegrees <=
                widget.stabilityConfig.angularToleranceDegrees;

        return Stack(
          fit: StackFit.expand,
          clipBehavior: Clip.hardEdge,
          children: [
            const ColoredBox(color: Colors.black),

            if (_frames.isNotEmpty)
              Positioned.fill(
                child: SphereIncrementalPreview(
                  frames: List.unmodifiable(_frames),
                  orientation: orientation,
                  horizontalFov: _captureHorizontalFov ?? 60,
                  verticalFov: _captureVerticalFov ?? 80,
                ),
              ),

            if (guide != null) ...[
              // Mira fixa no centro da câmera.
              Positioned(
                left: imageRect.center.dx - 21,
                top: imageRect.center.dy - 21,
                child: const IgnorePointer(
                  child: Icon(
                    Icons.add,
                    size: 42,
                    color: Colors.white,
                    shadows: [Shadow(color: Colors.black87, blurRadius: 8)],
                  ),
                ),
              ),

              for (final item in projections)
                Positioned(
                  left:
                      imageRect.left +
                      (item.projection.x + 1) * imageRect.width / 2 -
                      16,
                  top:
                      imageRect.top +
                      (item.projection.y + 1) * imageRect.height / 2 -
                      16,
                  child: IgnorePointer(
                    child: Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: item.target.id == match?.target.id
                            ? targetAligned
                                  ? Colors.green
                                  : Colors.amber
                            : Colors.white,
                      ),
                      alignment: Alignment.center,
                      child: Text(
                        '${guide.targets.indexOf(item.target) + 1}',
                        style: const TextStyle(
                          color: Colors.black87,
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  ),
                ),

              if (match != null)
                Positioned(
                  top: 16,
                  left: 16,
                  right: 16,
                  child: IgnorePointer(
                    child: Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.65),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          targetReady
                              ? 'Alinhado! Pronto para capturar'
                              : readiness == SphereCaptureReadiness.moving
                              ? 'Mantenha o celular estável'
                              : readiness == SphereCaptureReadiness.stabilizing
                              ? 'Estabilizando...'
                              : match.errorDegrees <=
                                        widget
                                            .stabilityConfig
                                            .angularToleranceDegrees &&
                                    match.rollErrorDegrees != null &&
                                    match.target.rollToleranceDegrees != null &&
                                    match.rollErrorDegrees! >
                                        match.target.rollToleranceDegrees!
                              ? 'Corrija a inclinação'
                              : !projections.any(
                                  (item) => item.target.id == match!.target.id,
                                )
                              ? 'Gire até encontrar o alvo'
                              : 'Alinhe o círculo com a mira',
                          style: TextStyle(
                            color: targetReady
                                ? Colors.greenAccent
                                : Colors.white,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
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
    debugPrint('[Sphere360] Captura aguardando: $reason');
  }

  Future<void> _startGuidedCapture() async {
    if (_isPlanningCapture) return;
    setState(() => _isPlanningCapture = true);
    // Aguarda o frame para que o indicador apareça antes do cálculo síncrono.
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;

    try {
      _prepareGuidedCapture();
    } finally {
      if (mounted) setState(() => _isPlanningCapture = false);
    }
  }

  void _prepareGuidedCapture() {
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
    final horizontalFov = swapsFovAxes
        ? optics.estimatedVerticalFovDeg!
        : optics.estimatedHorizontalFovDeg!;
    final verticalFov = swapsFovAxes
        ? optics.estimatedHorizontalFovDeg!
        : optics.estimatedVerticalFovDeg!;
    _captureHorizontalFov = horizontalFov;
    _captureVerticalFov = verticalFov;

    final direction = SphereCameraDirection.fromOrientation(orientation);

    final useGuided16 = _configuredPlan == 'guided16';
    late final SphereCaptureGuide guide;
    late final String selectedPlanId;

    if (useGuided16) {
      final fixedPlan = SphericalCapturePlanner(
        SphericalCapturePlannerConfig(
          horizontalFovDegrees: horizontalFov,
          verticalFovDegrees: verticalFov,
          angularToleranceDegrees:
              widget.stabilityConfig.angularToleranceDegrees,
          rollUncertaintyDegrees: 0,
          sampleCount: 1024,
          minimumCoveragePercent: 99.5,
          minimumRobustCoveragePercent: 98,
        ),
      ).guided16(initialHeading: direction.heading);

      if (fixedPlan.valid) {
        guide = SphereCaptureGuide.fromGuided16(
          initialHeading: direction.heading,
        );
        selectedPlanId = 'guided16';
      } else {
        // Procura a menor distribuição em anéis validada para o FOV medido,
        // com cobertura robusta e um limite superior de 28 fotos.
        final adaptivePlan = SphericalCapturePlanner(
          SphericalCapturePlannerConfig(
            horizontalFovDegrees: horizontalFov,
            verticalFovDegrees: verticalFov,
            targetOverlap: 0.20,
            angularToleranceDegrees:
                widget.stabilityConfig.angularToleranceDegrees,
            rollUncertaintyDegrees: 0,
            sampleCount: 1024,
            minimumCoveragePercent: 99.5,
            minimumRobustCoveragePercent: 98,
            minimumPairOverlap: 0.15,
            maximumPhotographs: 28,
            maximumCandidates: 300,
          ),
        ).findBest(initialHeading: direction.heading);

        if (adaptivePlan == null) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text(
                'Não encontrei um plano completo de até 28 fotos para esta lente. '
                'Tente usar a ultrawide.',
              ),
            ),
          );
          return;
        }

        guide = SphereCaptureGuide.fromTargets([
          for (final target in adaptivePlan.targets)
            SphereCaptureTarget(
              id: target.id,
              heading: target.heading,
              elevation: target.elevation,
              sourcePlanId: adaptivePlan.id,
            ),
        ]);
        selectedPlanId = adaptivePlan.id;

        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'Plano otimizado: ${guide.targets.length} fotos, '
                'cobertura estimada de '
                '${adaptivePlan.nominal.coveragePercent.toStringAsFixed(1)}% '
                '(robusta: '
                '${adaptivePlan.robust.coveragePercent.toStringAsFixed(1)}%).',
              ),
            ),
          );
        }
      }
    } else {
      guide = SphereCaptureGuide.fromStructured16(
        initialHeading: direction.heading,
      );
      selectedPlanId = 'structured16';
    }

    if (kDebugMode) {
      debugPrint(
        '[Sphere360] Plano $selectedPlanId; '
        '${guide.targets.length} fotos; FOV '
        '${horizontalFov.toStringAsFixed(2)}° x '
        '${verticalFov.toStringAsFixed(2)}°',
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

  Widget _buildGuideStatus() {
    final guide = _guide;
    final orientation = _orientation;

    if (guide == null) {
      if (_isPlanningCapture) {
        return const Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 28,
              height: 28,
              child: CircularProgressIndicator(
                strokeWidth: 3,
                color: Colors.amber,
              ),
            ),
            SizedBox(height: 10),
            Text(
              'Calculando o campo de visão e os alvos…',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.white),
            ),
          ],
        );
      }
      return OutlinedButton.icon(
        onPressed: orientation == null || _isPlanningCapture
            ? null
            : _startGuidedCapture,
        icon: const Icon(Icons.explore),
        label: const Text('Iniciar captura guiada'),
      );
    }

    if (orientation == null) {
      return const Text(
        'Aguardando orientação...',
        style: TextStyle(color: Colors.white),
      );
    }

    final direction = SphereCameraDirection.fromOrientation(orientation);

    final match = _getCurrentTargetMatch(direction, orientation: orientation);

    if (match == null) {
      return const Text(
        'Todos os alvos capturados!',
        style: TextStyle(color: Colors.greenAccent),
      );
    }

    final aligned = _captureReadiness != SphereCaptureReadiness.misaligned;
    final instruction = _isCapturing
        ? 'Capturando'
        : switch (_captureReadiness) {
            SphereCaptureReadiness.misaligned => 'Aponte para o alvo',
            SphereCaptureReadiness.moving => 'Mantenha o celular estável',
            SphereCaptureReadiness.stabilizing => 'Estabilizando...',
            SphereCaptureReadiness.ready => 'Pronto — capturando',
          };

    final headingDelta =
        (match.target.heading - direction.heading + 540) % 360 - 180;

    final elevationDelta = match.target.elevation - direction.elevation;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          'Alvos: ${guide.capturedCount}/${guide.totalCount}',
          style: const TextStyle(color: Colors.white),
        ),

        const SizedBox(height: 8),

        Text(
          'Direção: ${direction.heading.toStringAsFixed(0)}° | '
          'Elevação: ${direction.elevation.toStringAsFixed(0)}°',
          style: const TextStyle(color: Colors.white70),
        ),

        const SizedBox(height: 8),

        Text(
          aligned ? 'Alinhado — $instruction' : instruction,
          style: TextStyle(
            color: aligned ? Colors.greenAccent : Colors.orangeAccent,
            fontWeight: FontWeight.bold,
          ),
        ),

        if (_visualValidationInProgress)
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text(
              'Analisando sobreposição…',
              style: TextStyle(color: Colors.white70, fontSize: 12),
            ),
          )
        else if (_visualValidationReport != null)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              switch (_visualValidationReport!.status) {
                SphereVisualValidationStatus.compatible =>
                  'Sobreposição visual validada',
                SphereVisualValidationStatus.potentialMisalignment =>
                  'Possível desalinhamento com vizinhas',
                SphereVisualValidationStatus.inconclusive =>
                  'Sobreposição inconclusiva',
              },
              style: TextStyle(
                color: switch (_visualValidationReport!.status) {
                  SphereVisualValidationStatus.compatible => Colors.greenAccent,
                  SphereVisualValidationStatus.potentialMisalignment =>
                    Colors.orangeAccent,
                  SphereVisualValidationStatus.inconclusive => Colors.white70,
                },
                fontSize: 12,
              ),
            ),
          ),

        if (_coverageReport != null)
          Text(
            'Cobertura estimada: ${_coverageReport!.coveragePercent.toStringAsFixed(1)}%'
            '${_coverageReport!.uncoveredPercent > 0 ? ' · há regiões descobertas' : ''}',
            style: TextStyle(
              color: _coverageReport!.uncoveredPercent > 0
                  ? Colors.orangeAccent
                  : Colors.greenAccent,
              fontSize: 12,
            ),
          ),

        if (!aligned)
          Text(
            'Horizontal: ${headingDelta.abs().toStringAsFixed(0)}° '
            '${headingDelta >= 0 ? "à direita" : "à esquerda"}\n'
            'Vertical: ${elevationDelta.abs().toStringAsFixed(0)}° '
            '${elevationDelta >= 0 ? "para cima" : "para baixo"}',
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white70, fontSize: 12),
          ),
      ],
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
        debugPrint('[Sphere360] Erro no sensor: $error');
        debugPrintStack(stackTrace: stackTrace);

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
        debugPrint(
          '[Sphere360][Sync] método=${syncSelection?.method ?? 'none'} '
          'confiável=${syncSelection?.reliable ?? false} '
          'deltaNs=${syncSelection?.deltaNanos ?? 'n/a'} '
          'cameraTs=${picture.sensorTimestamp ?? 'n/a'} '
          'source=${picture.sensorTimestampSource ?? 'n/a'}',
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

        debugPrint(
          '[Sphere360] JPEG armazenado: '
          '${size.width}x${size.height}',
        );

        debugPrint(
          '[Sphere360] JPEG após orientação EXIF: '
          '${displayWidth}x$displayHeight',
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

      debugPrint('[Sphere360] Foto salva: ${savedImage.path}');

      // Recalcula a cobertura com as poses realmente sincronizadas.
      _updateCoverageReport();

      // A análise é experimental, não bloqueia o próximo alvo e roda no
      // executor nativo. A captura e seus metadados permanecem inalterados.
      if (widget.visualValidationEnabled && kDebugMode && _frames.length > 1) {
        unawaited(_validateVisualOverlap());
      }

      debugPrint(
        '[Sphere360] Progresso: '
        '${_guide?.capturedCount}/${_guide?.totalCount}',
      );
    } catch (error) {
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
        debugPrint(
          '[Sphere360][VisualValidation] ${report.frameId}: '
          '${report.status.name} (${report.pairs.length} pares, '
          '${report.elapsedMilliseconds} ms)',
        );
      }
    } catch (error, stackTrace) {
      debugPrint('[Sphere360][VisualValidation] inconclusive: $error');
      debugPrintStack(stackTrace: stackTrace);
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
      debugPrint('[Sphere360][Coverage] atualização indisponível: $error');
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
          debugPrint(
            '[Sphere360][Calibration] relatório salvo; '
            'status=${calibration.status} '
            'intrinsics=${calibration.intrinsicCalibration.length} '
            'distortion=${calibration.distortion?.length ?? 0} '
            'correction=${calibration.distortionCorrectionMode}',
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
      debugPrint(
        '[Sphere360][Panorama] Gerada: ${result.path} '
        '(${result.width}x${result.height}, '
        '${result.coveragePercent.toStringAsFixed(2)}% projetado)',
      );
      for (final warning in result.warnings) {
        debugPrint('[Sphere360][Panorama] Aviso: $warning');
      }
    } catch (error, stackTrace) {
      // A sessão já foi salva; falha no processamento não pode impedir o
      // retorno à galeria nem apagar os JPEGs originais.
      debugPrint('[Sphere360][Panorama] Geração indisponível: $error');
      debugPrintStack(stackTrace: stackTrace);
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
      debugPrint(
        '[Sphere360][Coverage] Relatório indisponível: guia não inicializado.',
      );
      return;
    }
    if (optics == null) {
      debugPrint(
        '[Sphere360][Coverage] Relatório indisponível: óptica não carregada.',
      );
      return;
    }

    final horizontalFov = _captureHorizontalFov;
    final verticalFov = _captureVerticalFov;
    if (horizontalFov == null || verticalFov == null) {
      debugPrint(
        '[Sphere360][Coverage] Relatório indisponível: FOV não informado.',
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
      debugPrint(
        '[Sphere360][Coverage] Fotos: '
        '${report.capturedPhotoCount}/${report.plannedPhotoCount}',
      );
      debugPrint(
        '[Sphere360][Coverage] FOV utilizado: '
        '${report.horizontalFov.toStringAsFixed(2)}° x '
        '${report.verticalFov.toStringAsFixed(2)}°',
      );
      debugPrint(
        '[Sphere360][Coverage] Cobertura planejada: '
        '${report.plannedCoveragePercent.toStringAsFixed(2)}%',
      );
      debugPrint(
        '[Sphere360][Coverage] Cobertura estimada: '
        '${report.coveragePercent.toStringAsFixed(2)}%',
      );
      debugPrint(
        '[Sphere360][Coverage] Sobreposição estimada: '
        '${report.overlapPercent.toStringAsFixed(2)}%',
      );
      debugPrint(
        '[Sphere360][Coverage] Região descoberta: '
        '${report.uncoveredPercent.toStringAsFixed(2)}%',
      );
      debugPrint(
        '[Sphere360][Coverage] Componentes conectados: '
        '${report.connectedComponents}',
      );
      debugPrint(
        '[Sphere360][Coverage] Fotografias isoladas: '
        '${report.isolatedPhotos}',
      );
    } catch (error, stackTrace) {
      debugPrint('[Sphere360][Coverage] Erro ao gerar relatório: $error');
      debugPrintStack(stackTrace: stackTrace);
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
    return Scaffold(
      backgroundColor: const Color(0xFF07151D),
      appBar: AppBar(
        backgroundColor: const Color(0xFF07151D),
        foregroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        title: const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Captura guiada',
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
            ),
            Text(
              'Panorâmica 360°',
              style: TextStyle(fontSize: 12, color: Colors.white70),
            ),
          ],
        ),
        leading: IconButton(
          icon: const Icon(Icons.close),
          onPressed: _isFinishing ? null : _cancelCapture,
        ),
        actions: [
          TextButton(
            onPressed:
                _isCapturing || _isReverting || _isFinishing || _frames.isEmpty
                ? null
                : _completeCapture,
            style: TextButton.styleFrom(
              foregroundColor: const Color(0xFF7DE2D1),
              textStyle: const TextStyle(fontWeight: FontWeight.w700),
            ),
            child: _isFinishing
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      const SizedBox(width: 8),
                      Text(_finishingMessage ?? 'Processando…'),
                    ],
                  )
                : const Text('Finalizar'),
          ),
        ],
      ),
      body: Stack(
        children: [
          _buildBody(),
          if (_isFinishing)
            Positioned.fill(
              child: ColoredBox(
                color: Colors.black54,
                child: Center(
                  child: Card(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const CircularProgressIndicator(),
                          const SizedBox(height: 16),
                          Text(_finishingMessage ?? 'Finalizando…'),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildBody() {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            'Erro ao inicializar a câmera:\n$_error',
            style: const TextStyle(color: Colors.white),
            textAlign: TextAlign.center,
          ),
        ),
      );
    }

    if (_cameraBackend == null) {
      return const Center(child: CircularProgressIndicator());
    }

    return Column(
      children: [
        Expanded(child: _buildCameraGuideOverlay()),

        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: const Color(0xFF142B36),
              borderRadius: BorderRadius.circular(28),
              border: Border.all(color: Colors.white.withValues(alpha: .08)),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 16, 18, 20),
              child: Column(
                children: [
                  if (_orientationError != null)
                    Text(
                      'Erro no sensor: $_orientationError',
                      style: const TextStyle(color: Color(0xFFFF9B9B)),
                    ),
                  _buildGuideStatus(),

                  const SizedBox(height: 16),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(
                        Icons.photo_camera_back_outlined,
                        color: Color(0xFF7DE2D1),
                        size: 20,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        'Fotos capturadas',
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: .72),
                          fontSize: 14,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '${_frames.length}',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 18,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (_guide != null) ...[
                        Text(
                          ' / ${_guide!.totalCount}',
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: .62),
                            fontSize: 14,
                          ),
                        ),
                      ],
                    ],
                  ),

                  const SizedBox(height: 12),

                  OutlinedButton.icon(
                    onPressed: _frames.isEmpty || _isCapturing || _isReverting
                        ? null
                        : _undoLastCapture,
                    icon: const Icon(Icons.replay),
                    label: const Text('Refazer última foto'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: BorderSide(
                        color: Colors.white.withValues(alpha: .22),
                      ),
                      minimumSize: const ui.Size(48, 46),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(15),
                      ),
                    ),
                  ),

                  const SizedBox(height: 14),

                  IconButton.filled(
                    onPressed:
                        _isCapturing ||
                            (_guide != null && _orientationError == null)
                        ? null
                        : () => _capturePhoto(),
                    iconSize: 34,
                    style: IconButton.styleFrom(
                      backgroundColor: const Color(0xFF087E8B),
                      foregroundColor: Colors.white,
                      disabledBackgroundColor: const Color(0xFF31535A),
                      minimumSize: const ui.Size(72, 72),
                      shape: const CircleBorder(
                        side: BorderSide(color: Color(0xFF7DE2D1), width: 3),
                      ),
                    ),
                    icon: _isCapturing
                        ? const CircularProgressIndicator()
                        : const Icon(Icons.camera_alt),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}
