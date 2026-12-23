import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../camera/backends/sphere_camera_backend.dart';
import '../../camera/models/camera_optics.dart';
import '../../camera/models/sphere_camera_option.dart';
import '../../logging/sphere_logger.dart';
import '../../orientation/sphere_orientation.dart';
import '../../orientation/sphere_orientation_service.dart';
import '../coverage/sphere_capture_coverage_report.dart';
import '../guidance/sphere_capture_guide.dart';
import '../guidance/sphere_capture_stability.dart';
import '../guidance/sphere_guided_capture_tracker.dart';
import '../guidance/sphere_sweep_capture_tracker.dart';
import '../models/sphere_capture_session.dart';
import '../planning/sphere_capture_plan_runner.dart';
import '../services/sphere_capture_finalizer.dart';
import '../services/sphere_session_store.dart';
import '../validation/sphere_capture_visual_validation.dart';
import 'widgets/sphere_capture_status_views.dart';

class SphereCaptureScreen extends StatefulWidget {
  final ValueChanged<SphereCaptureSession> onCompleted;
  final VoidCallback onCancelled;
  final SphereCameraBackendKind cameraBackend;
  final String? camera2CameraId;
  final SphereCameraOption? cameraOption;
  final SphereCaptureStabilityConfig stabilityConfig;
  final bool visualValidationEnabled;
  final SphereCaptureMode initialCaptureMode;

  const SphereCaptureScreen({
    super.key,
    required this.onCompleted,
    required this.onCancelled,
    this.cameraBackend = SphereCameraBackendKind.cameraX,
    this.camera2CameraId,
    this.cameraOption,
    this.stabilityConfig = const SphereCaptureStabilityConfig(),
    this.visualValidationEnabled = kDebugMode,
    this.initialCaptureMode = SphereCaptureMode.fullSphere,
  });

  @override
  State<SphereCaptureScreen> createState() => _SphereCaptureScreenState();
}

class _SphereCaptureScreenState extends State<SphereCaptureScreen> {
  final String _sessionId = SphereSessionStore.generateSessionId();
  final DateTime _sessionCreatedAt = DateTime.now();
  final SphereCaptureFinalizer _finalizer = const SphereCaptureFinalizer();
  final List<SphereCapturedFrame> _frames = [];

  late final SphereGuidedCaptureTracker _tracker;
  SphereSweepCaptureTracker? _sweepTracker;
  SphereSweepFeedback _sweepFeedback = SphereSweepFeedback.ready;
  bool _isSweeping = false;
  bool _finishAfterCapture = false;
  SphereCameraBackend? _cameraBackend;
  StreamSubscription<SphereOrientation>? _orientationSubscription;

  SphereOrientation? _orientation;
  SphereCaptureGuide? _guide;
  CameraOptics? _cameraOptics;
  double? _captureHorizontalFov;
  double? _captureVerticalFov;
  String? _orientationError;
  SphereCaptureTarget? _activeTarget;
  SphereCaptureReadiness _captureReadiness = SphereCaptureReadiness.misaligned;

  DateTime _lastOrientationUpdate = DateTime.fromMillisecondsSinceEpoch(0);

  bool _isLoading = true;
  bool _isPlanningCapture = false;
  bool _isCapturing = false;
  bool _isReverting = false;
  bool _isFinishing = false;
  bool _visualValidationInProgress = false;

  String _capturePlanId = 'fov';
  late SphereCaptureMode _captureMode;
  String? _finishingMessage;
  String? _error;
  SphereVisualValidationReport? _visualValidationReport;
  SphereCaptureCoverageReport? _coverageReport;

  @override
  void initState() {
    super.initState();
    _captureMode = widget.initialCaptureMode;
    _tracker = SphereGuidedCaptureTracker(
      stabilityConfig: widget.stabilityConfig,
    );
    _initializeCamera();
    _startOrientationTracking();
  }

  Future<void> _initializeCamera() async {
    SphereCameraBackend? backend;
    try {
      backend = _finalizer.createCameraBackend(
        defaultBackend: widget.cameraBackend,
        option: widget.cameraOption,
        camera2CameraId: widget.camera2CameraId,
      );
      await backend.initialize();
      if (!mounted) {
        await backend.dispose();
        return;
      }
      _cameraBackend = backend;
      setState(() => _isLoading = false);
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

  Future<void> _loadCameraOptics(SphereCameraBackend backend) async {
    try {
      final optics = await backend.getOptics();
      if (!mounted) return;
      setState(() => _cameraOptics = optics);
    } catch (error, stackTrace) {
      SphereLogger.error(
        'Erro ao consultar câmera',
        error: error,
        stackTrace: stackTrace,
        tag: 'Camera',
      );
    }
  }

  void _startOrientationTracking() {
    _orientationSubscription = SphereOrientationService().watch().listen(
      (orientation) {
        if (!mounted) return;
        _orientation = orientation;
        _tracker.recordSample(orientation);
        _processGuidedCapture(orientation);

        final now = DateTime.now();
        if (now.difference(_lastOrientationUpdate) <
            const Duration(milliseconds: 100)) {
          return;
        }
        _lastOrientationUpdate = now;
        setState(() => _orientationError = null);
      },
      onError: (Object error, StackTrace stackTrace) {
        SphereLogger.error(
          'Erro no sensor de orientação',
          error: error,
          stackTrace: stackTrace,
          tag: 'Sensor',
        );
        if (!mounted) return;
        _tracker.resetAlignment();
        setState(() => _orientationError = error.toString());
      },
    );
  }

  void _processGuidedCapture(SphereOrientation orientation) {
    if (_isSweeping && _sweepTracker != null) {
      final eval = _sweepTracker!.evaluate(
        orientation: orientation,
        isBusy: _isCapturing || _isReverting || _isFinishing,
      );
      _sweepFeedback = eval.feedback;
      if (eval.shouldCapture) {
        _capturePhoto(pose: orientation);
      } else if (eval.feedback == SphereSweepFeedback.complete &&
          _frames.length >= 4 &&
          !_isCapturing &&
          !_isFinishing) {
        unawaited(_completeCapture());
      }
      return;
    }

    final evaluation = _tracker.evaluate(
      orientation: orientation,
      guide: _guide,
      activeTarget: _activeTarget,
      isBusy: _isCapturing || _isReverting,
    );
    _captureReadiness = evaluation.readiness;
    _tracker.logBlockIfNeeded(evaluation.blockReason);
    if (evaluation.shouldCapture && _activeTarget != null) {
      _capturePhoto(target: _activeTarget, pose: orientation);
    }
  }

  void _showMessage(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _startGuidedCapture() async {
    final orientation = _orientation;
    if (orientation == null || _isPlanningCapture || _guide != null) return;

    setState(() => _isPlanningCapture = true);
    try {
      PreparedCaptureGuide? prepared;
      final optics = _cameraOptics;
      if (optics != null &&
          optics.estimatedHorizontalFovDeg != null &&
          optics.estimatedVerticalFovDeg != null) {
        prepared = await prepareGuidedCapturePlan(
          orientation: orientation,
          optics: optics,
          backend: _cameraBackend,
          angularToleranceDegrees: widget.stabilityConfig.angularToleranceDegrees,
          useGuided16: true,
          mode: _captureMode,
        );
      } else {
        const fallbackH = 56.28;
        const fallbackV = 70.98;
        final direction = SphereCameraDirection.fromOrientation(orientation);
        final computed = await runCapturePlanComputation(
          CapturePlanRequest(
            horizontalFov: fallbackH,
            verticalFov: fallbackV,
            angularToleranceDegrees:
                widget.stabilityConfig.angularToleranceDegrees,
            initialHeading: direction.heading,
            useGuided16: true,
            mode: _captureMode,
          ),
        );
        if (computed != null) {
          final guide = computed.toGuide();
          prepared = PreparedCaptureGuide(
            guide: guide,
            initialTarget: guide
                .nearest(direction, orientation: orientation)
                ?.target,
            planId: computed.planId,
            horizontalFov: fallbackH,
            verticalFov: fallbackV,
            infoMessage:
                'Plano guiado: ${guide.targets.length} fotos pré-calculadas.',
          );
        }
      }

      if (!mounted) return;
      if (prepared == null) {
        _showMessage('Não foi possível calcular um plano de captura para esta lente.');
        return;
      }

      _tracker.resetAlignment(clearCooldown: true);
      setState(() {
        _guide = prepared!.guide;
        _activeTarget = prepared.initialTarget;
        _capturePlanId = prepared.planId;
        _captureHorizontalFov = prepared.horizontalFov;
        _captureVerticalFov = prepared.verticalFov;
        _isSweeping = false;
        _sweepTracker = null;
      });
      if (prepared.infoMessage != null) {
        _showMessage(prepared.infoMessage!);
      }
    } catch (error, stackTrace) {
      SphereLogger.error(
        'Erro ao planejar captura guiada',
        error: error,
        stackTrace: stackTrace,
        tag: 'Planner',
      );
      _showMessage('Erro ao planejar captura: $error');
    } finally {
      if (mounted) setState(() => _isPlanningCapture = false);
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

    setState(() => _isCapturing = true);
    try {
      final captureRequestedAt = DateTime.now();
      final picture = await backend.capture();
      // Ponto médio da exposição (mais fiel ao instante da imagem que o início).
      final exposureMidpointNanos = picture.sensorTimestamp == null
          ? null
          : picture.sensorTimestamp! + ((picture.exposureTimeNanos ?? 0) ~/ 2);
      final effectiveFallbackPose = pose ?? _orientation;
      final syncSelection = _tracker.selectOrientationForPicture(
        exposureMidpointNanos,
        picture.sensorTimestampSource,
        fallback: effectiveFallbackPose,
      );
      final capturedFrame = await _finalizer.saveCapturedPicture(
        sessionId: _sessionId,
        frameNumber: _frames.length + 1,
        backend: backend,
        picture: picture,
        capturedAt: captureRequestedAt,
        target: target,
        syncSelection: syncSelection,
        fallbackPose: effectiveFallbackPose,
      );

      if (!mounted) return;
      setState(() {
        _frames.add(capturedFrame);
        if (_isSweeping && _sweepTracker != null) {
          final poseForSweep = capturedFrame.orientation ?? pose;
          if (poseForSweep != null) {
            _sweepTracker!.markCapturedOrientation(poseForSweep);
            if (_sweepTracker!.isComplete) {
              _sweepFeedback = SphereSweepFeedback.complete;
            }
          }
        }
        if (target != null && _guide != null) {
          _guide!.markCaptured(target.id);
          final currentOrientation = _orientation ?? pose;
          _activeTarget = currentOrientation == null
              ? null
              : _guide!
                    .nearest(
                      SphereCameraDirection.fromOrientation(currentOrientation),
                      orientation: currentOrientation,
                    )
                    ?.target;
          if (_guide!.isComplete) {
            _finishAfterCapture = true;
          }
        }
      });

      SphereLogger.info(
        'Foto salva: ${capturedFrame.path} '
        '(${_guide?.capturedCount}/${_guide?.totalCount})',
        tag: 'Capture',
      );

      final report = _finalizer.calculateCoverage(
        guide: _guide,
        frames: _frames,
        horizontalFov: _captureHorizontalFov,
        verticalFov: _captureVerticalFov,
      );
      if (mounted && report != null) {
        setState(() => _coverageReport = report);
      }

      if (!_isSweeping &&
          widget.visualValidationEnabled &&
          kDebugMode &&
          _frames.length > 1) {
        unawaited(_runVisualValidation());
      }
    } catch (error, stackTrace) {
      SphereLogger.error(
        'Erro ao capturar foto',
        error: error,
        stackTrace: stackTrace,
        tag: 'Capture',
      );
      _showMessage('Erro ao capturar: $error');
    } finally {
      _tracker.resetAlignment();
      if (mounted) setState(() => _isCapturing = false);
      if (_finishAfterCapture && mounted) {
        _finishAfterCapture = false;
        unawaited(_completeCapture());
      }
    }
  }

  Future<void> _runVisualValidation() async {
    if (_visualValidationInProgress || _frames.length < 2) return;
    final horizontalFov = _captureHorizontalFov;
    final verticalFov = _captureVerticalFov;
    if (horizontalFov == null || verticalFov == null) return;

    setState(() => _visualValidationInProgress = true);
    try {
      final report = await _finalizer.validateVisualOverlap(
        sessionId: _sessionId,
        frames: List<SphereCapturedFrame>.of(_frames),
        horizontalFov: horizontalFov,
        verticalFov: verticalFov,
      );
      if (mounted && report != null) {
        setState(() => _visualValidationReport = report);
      }
    } finally {
      if (mounted) setState(() => _visualValidationInProgress = false);
    }
  }

  Future<void> _undoLastCapture() async {
    if (_frames.isEmpty || _isCapturing || _isReverting) return;
    final frame = _frames.last;
    setState(() => _isReverting = true);
    try {
      await _finalizer.deleteFrameFile(frame.path);
      if (!mounted) return;
      _tracker.resetAlignment(clearCooldown: true);
      setState(() {
        _frames.removeLast();
        final targetId = frame.targetId;
        final guide = _guide;
        if (targetId != null && guide != null) {
          guide.unmarkCaptured(targetId);
          _activeTarget = guide.targets
              .where((t) => t.id == targetId)
              .firstOrNull;
        }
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
      _showMessage('Não foi possível refazer a fotografia: $error');
    } finally {
      if (mounted) setState(() => _isReverting = false);
    }
  }

  void _logDebugCoverage() {
    _finalizer.logDebugCoverageReport(
      guide: _guide,
      optics: _cameraOptics,
      frames: _frames,
      horizontalFov: _captureHorizontalFov,
      verticalFov: _captureVerticalFov,
    );
  }

  Future<void> _completeCapture() async {
    if (_frames.isEmpty || _isFinishing) return;
    if (_isCapturing) {
      setState(() {
        _isSweeping = false;
        _finishAfterCapture = true;
      });
      return;
    }
    setState(() {
      _isSweeping = false;
      _isFinishing = true;
      _finishingMessage = 'Salvando a sessão…';
    });

    double? resolvedHorizontalFov = _captureHorizontalFov;
    double? resolvedVerticalFov = _captureVerticalFov;
    if ((resolvedHorizontalFov == null || resolvedVerticalFov == null) &&
        _cameraOptics != null &&
        _cameraOptics!.estimatedHorizontalFovDeg != null &&
        _cameraOptics!.estimatedVerticalFovDeg != null) {
      final geometry = resolveEffectivePortraitFov(
        _cameraOptics!,
        backend: _cameraBackend,
      );
      resolvedHorizontalFov ??= geometry.horizontalFovDegrees;
      resolvedVerticalFov ??= geometry.verticalFovDegrees;
    }

    final session = _finalizer.buildSession(
      sessionId: _sessionId,
      frames: _frames,
      createdAt: _sessionCreatedAt,
      horizontalFov: resolvedHorizontalFov,
      verticalFov: resolvedVerticalFov,
      optics: _cameraOptics,
      cameraId: _cameraBackend?.cameraId,
      capturePlanId: _capturePlanId,
    );

    try {
      await _finalizer.saveAndGeneratePanorama(
        session: session,
        onStatusChanged: (message) {
          if (mounted) setState(() => _finishingMessage = message);
        },
      );
      _logDebugCoverage();
      if (!mounted) return;
      widget.onCompleted(session);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _isFinishing = false;
        _finishingMessage = null;
      });
      _showMessage('Não foi possível salvar a sessão: $error');
    }
  }

  void _cancelCapture() {
    _logDebugCoverage();
    widget.onCancelled();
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
      appBar: SphereCaptureAppBar(
        subtitle: lensSubtitle,
        hasFrames: _frames.isNotEmpty,
        canCancel: !_isFinishing,
        canFinish: canFinish,
        onCancel: _cancelCapture,
        onFinish: _completeCapture,
      ),
      body: Stack(
        children: [
          _buildBody(),
          if (_isFinishing)
            SphereCaptureLoadingOverlay(
              title: _finishingMessage ?? 'Finalizando captura…',
              subtitle: 'Organizando as fotos da sessão.',
            ),
        ],
      ),
    );
  }

  Widget _buildBody() {
    if (_isLoading || _cameraBackend == null || _error != null) {
      return SphereCaptureCameraStatusView(error: _error);
    }
    final preview = _cameraBackend?.isInitialized == true
        ? _cameraBackend!.buildPreview(screenQuarterTurns: 0)
        : null;
    return SphereCaptureWorkspace(
      captureMode: _captureMode,
      onCaptureModeChanged: (mode) => setState(() => _captureMode = mode),
      cameraPreview: preview,
      isSweeping: _isSweeping,
      sweepTracker: _sweepTracker,
      sweepFeedback: _sweepFeedback,
      guide: _guide,
      orientation: _orientation,
      activeTarget: _activeTarget,
      frames: _frames,
      horizontalFov:
          _captureHorizontalFov ??
          _cameraOptics?.estimatedHorizontalFovDeg ??
          56.28,
      verticalFov:
          _captureVerticalFov ??
          _cameraOptics?.estimatedVerticalFovDeg ??
          70.98,
      readiness: _captureReadiness,
      stabilityConfig: widget.stabilityConfig,
      orientationError: _orientationError,
      isPlanningCapture: _isPlanningCapture,
      isCapturing: _isCapturing,
      isReverting: _isReverting,
      isFinishing: _isFinishing,
      coverageReport: _coverageReport,
      visualValidationInProgress: _visualValidationInProgress,
      visualValidationReport: _visualValidationReport,
      onStartGuided: _startGuidedCapture,
      onUndoLast: _undoLastCapture,
      onManualCapture: () => _capturePhoto(pose: _orientation),
      onComplete: _completeCapture,
    );
  }
}
