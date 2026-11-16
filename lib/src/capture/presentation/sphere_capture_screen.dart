import 'dart:io';
import 'dart:async';
import 'dart:ui' as ui;

import '../../camera/backends/camera2_backend.dart';
import '../../camera/backends/flutter_camera_backend.dart';
import '../../camera/backends/sphere_camera_backend.dart';
import '../../orientation/sphere_orientation.dart';
import '../../orientation/sphere_orientation_service.dart';
import '../guidance/sphere_capture_guide.dart';
import '../coverage/sphere_capture_coverage_report.dart';
import 'widgets/sphere_coverage_panel.dart';
import '../../camera/models/camera_optics.dart';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:image_size_getter/image_size_getter.dart';
import 'package:image_size_getter/file_input.dart';

import 'dart:math' as math;

import '../models/sphere_capture_session.dart';
import '../services/sphere_session_store.dart';
import '../../camera/models/sphere_camera_option.dart';

class SphereCaptureScreen extends StatefulWidget {
  final ValueChanged<SphereCaptureSession> onCompleted;
  final VoidCallback onCancelled;
  final SphereCameraBackendKind cameraBackend;
  final String? camera2CameraId;
  final SphereCameraOption? cameraOption;

  const SphereCaptureScreen({
    super.key,
    required this.onCompleted,
    required this.onCancelled,
    this.cameraBackend = SphereCameraBackendKind.cameraX,
    this.camera2CameraId,
    this.cameraOption,
  });

  @override
  State<SphereCaptureScreen> createState() => _SphereCaptureScreenState();
}

class _SphereCaptureScreenState extends State<SphereCaptureScreen> {
  static const _structured16Requested = bool.fromEnvironment(
    'SPHERE_STRUCTURED_16',
    defaultValue: false,
  );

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

  int? _alignedSinceNanos;

  int _nextAllowedCaptureAtNanos = 0;

  static const double _maximumAngularSpeed = 8.0;

  static const int _requiredStableNanos = 700000000;

  static const int _captureCooldownNanos = 1500000000;

  DateTime _lastOrientationUpdate = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _lastCaptureBlockLog = DateTime.fromMillisecondsSinceEpoch(0);
  bool _isReverting = false;

  final List<SphereCapturedFrame> _frames = [];

  bool _isLoading = true;
  bool _isCapturing = false;
  bool _isFinishing = false;
  bool _usingStructured16 = false;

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
        SphereTargetProjection? projection;

        if (guide != null && orientation != null) {
          final direction = SphereCameraDirection.fromOrientation(orientation);

          match = _getCurrentTargetMatch(direction, orientation: orientation);

          if (match != null) {
            projection = SphereTargetProjection.project(
              target: match.target,
              orientation: orientation,
              horizontalFov: _cameraOptics?.estimatedVerticalFovDeg ?? 56.28,
              verticalFov: _cameraOptics?.estimatedHorizontalFovDeg ?? 70.98,
            );
          }
        }

        final width = constraints.maxWidth;
        final height = constraints.maxHeight;
        final screenQuarterTurns =
            MediaQuery.orientationOf(context) == Orientation.landscape ? 1 : 0;
        final geometry = backend.previewGeometry(
          screenQuarterTurns: screenQuarterTurns,
        );
        final imageRect = geometry.imageRectFor(ui.Size(width, height));

        return Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fromRect(
              rect: imageRect,
              child: ClipRect(
                child: backend.buildPreview(
                  screenQuarterTurns: screenQuarterTurns,
                ),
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

              // Alvo projetado na imagem.
              if (projection != null && match != null)
                Positioned(
                  left:
                      (imageRect.left +
                              (projection.x + 1) * imageRect.width / 2)
                          .clamp(
                            imageRect.left + 28.0,
                            imageRect.right - 28.0,
                          ) -
                      24,
                  top:
                      (imageRect.top +
                              (projection.y + 1) * imageRect.height / 2)
                          .clamp(
                            imageRect.top + 28.0,
                            imageRect.bottom - 28.0,
                          ) -
                      24,
                  child: IgnorePointer(
                    child: Container(
                      width: 48,
                      height: 48,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: match.isAligned
                              ? Colors.greenAccent
                              : Colors.orangeAccent,
                          width: 4,
                        ),
                        color: match.isAligned
                            ? Colors.green.withValues(alpha: 0.25)
                            : Colors.orange.withValues(alpha: 0.15),
                      ),
                      child: Icon(
                        match.isAligned ? Icons.check : Icons.circle_outlined,
                        size: 22,
                        color: Colors.white,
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
                          match.isAligned
                              ? 'Alinhado! Pronto para capturar'
                              : projection == null
                              ? 'Gire até encontrar o alvo'
                              : 'Alinhe o círculo com a mira',
                          style: TextStyle(
                            color: match.isAligned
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
                height: math.min(240.0, constraints.maxHeight * 0.40),
                child: IgnorePointer(
                  child: SphereCoveragePanel(
                    guide: guide,
                    activeTargetId: _activeTarget?.id,
                  ),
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
      if (guide != null) {
        _debugCaptureBlock('captura indisponível: alvo/estado ocupado');
      }
      return;
    }

    final direction = SphereCameraDirection.fromOrientation(orientation);

    final match = _getCurrentTargetMatch(direction, orientation: orientation);

    if (match == null || !match.isAligned) {
      _alignedSinceNanos = null;
      _debugCaptureBlock(
        match == null
            ? 'nenhum alvo pendente'
            : match.errorDegrees > 5
            ? 'erro angular ${match.errorDegrees.toStringAsFixed(1)}°'
            : 'roll fora da tolerância',
      );
      return;
    }

    final angularSpeed = _calculateAngularSpeed(previous, orientation);

    if (angularSpeed == null || angularSpeed > _maximumAngularSpeed) {
      _alignedSinceNanos = null;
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
      _debugCaptureBlock('cooldown ativo');
      return;
    }

    _alignedSinceNanos ??= now;

    final stableDuration = now - _alignedSinceNanos!;

    if (stableDuration < _requiredStableNanos) {
      _debugCaptureBlock(
        'estabilidade ${stableDuration ~/ 1000000}ms/${_requiredStableNanos ~/ 1000000}ms',
      );
      return;
    }

    // Impede que o mesmo alvo provoque múltiplos disparos.
    _alignedSinceNanos = null;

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

  void _startGuidedCapture() {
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
    final structured16 =
        kDebugMode &&
        _structured16Requested &&
        widget.cameraOption?.backend == SphereCameraBackendKind.camera2 &&
        widget.cameraOption?.label == 'Ultrawide' &&
        horizontalFov >= 70 &&
        horizontalFov <= 110 &&
        verticalFov >= 70 &&
        verticalFov <= 125;

    final guide = structured16
        ? SphereCaptureGuide.fromStructured16(initialHeading: direction.heading)
        : SphereCaptureGuide.fromCameraFov(
            initialHeading: direction.heading,
            horizontalFov: horizontalFov,
            verticalFov: verticalFov,
            desiredOverlap: 0.45,
          );

    if (kDebugMode && _structured16Requested) {
      debugPrint(
        structured16
            ? '[Sphere360] Experimento estruturado de 16 fotos ativado.'
            : '[Sphere360] Experimento de 16 fotos ignorado: '
                  'lente incompatível ou FOV indisponível.',
      );
    }

    setState(() {
      _guide = guide;
      _activeTarget = guide
          .nearest(direction, orientation: orientation)
          ?.target;
      _usingStructured16 = structured16;

      _alignedSinceNanos = null;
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
      return OutlinedButton.icon(
        onPressed: orientation == null ? null : _startGuidedCapture,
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

    final aligned = match.isAligned;
    final movement = _calculateAngularSpeed(_previousSensorSample, orientation);
    final instruction = !match.isAligned && match.errorDegrees > 5
        ? 'Aponte para o alvo'
        : !match.isRollAligned
        ? 'Corrija a inclinação'
        : _isCapturing
        ? 'Capturando'
        : movement == null || movement > _maximumAngularSpeed
        ? 'Mantenha o celular estável'
        : 'Mantenha o celular estável';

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
            orientation: pose,
            cameraId: backend.cameraId,
            imageWidth: picture.width,
            imageHeight: picture.height,
            sensorTimestamp: picture.sensorTimestamp,
            sensorTimestampSource: picture.sensorTimestampSource,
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

  Future<void> _completeCapture() async {
    if (_frames.isEmpty || _isCapturing || _isFinishing) return;

    setState(() => _isFinishing = true);
    final session = SphereCaptureSession(
      id: _sessionId,
      frames: _frames,
      createdAt: _sessionCreatedAt,
      horizontalFov: _captureHorizontalFov,
      verticalFov: _captureVerticalFov,
      sensorOrientation: _cameraOptics?.sensorOrientationDeg,
      cameraId: _cameraBackend?.cameraId,
    );

    try {
      await const SphereSessionStore().saveSession(session);
      _debugStructured16Report();
      if (!mounted) return;
      widget.onCompleted(session);
    } catch (error) {
      if (!mounted) return;
      setState(() => _isFinishing = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Não foi possível salvar a sessão: $error')),
      );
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
    if (!kDebugMode || !_usingStructured16) return;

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
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: const Text('Captura 360°'),
        leading: IconButton(
          icon: const Icon(Icons.close),
          onPressed: _cancelCapture,
        ),
        actions: [
          TextButton(
            onPressed:
                _isCapturing || _isReverting || _isFinishing || _frames.isEmpty
                ? null
                : _completeCapture,
            child: const Text('Finalizar'),
          ),
        ],
      ),
      body: _buildBody(),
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
          padding: const EdgeInsets.all(24),
          child: Column(
            children: [
              if (_orientationError != null)
                Text(
                  'Erro no sensor: $_orientationError',
                  style: const TextStyle(color: Colors.red),
                ),
              _buildGuideStatus(),

              const SizedBox(height: 12),
              Text(
                'Fotos capturadas: ${_frames.length}',
                style: const TextStyle(color: Colors.white, fontSize: 16),
              ),

              const SizedBox(height: 8),

              TextButton.icon(
                onPressed: _frames.isEmpty || _isCapturing || _isReverting
                    ? null
                    : _undoLastCapture,
                icon: const Icon(Icons.replay),
                label: const Text('Refazer última foto'),
              ),

              const SizedBox(height: 16),

              IconButton.filled(
                onPressed: _isCapturing || _guide != null
                    ? null
                    : () => _capturePhoto(),
                iconSize: 36,
                icon: _isCapturing
                    ? const CircularProgressIndicator()
                    : const Icon(Icons.camera_alt),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
