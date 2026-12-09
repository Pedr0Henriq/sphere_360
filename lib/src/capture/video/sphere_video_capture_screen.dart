import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../camera/models/camera2_models.dart';
import '../../camera/presentation/widgets/camera2_preview.dart';
import '../../camera/services/sphere_camera_permission_service.dart';
import '../../orientation/sphere_orientation.dart';
import '../../orientation/sphere_orientation_history.dart';
import '../../orientation/sphere_orientation_service.dart';
import '../services/sphere_session_store.dart';
import 'sphere_video_capture_service.dart';
import 'video_ring_plan.dart';

/// Embeddable Android capture route. The host owns navigation.
class SphereVideoCaptureScreen extends StatefulWidget {
  const SphereVideoCaptureScreen({
    super.key,
    this.cameraId,
    this.sessionStore = const SphereSessionStore(),
    required this.onCompleted,
    required this.onCancelled,
  });

  /// Optional Camera2 ID to try first, useful when comparing lenses.
  final String? cameraId;
  final SphereSessionStore sessionStore;
  final ValueChanged<SphereVideoCaptureResult> onCompleted;
  final VoidCallback onCancelled;

  @override
  State<SphereVideoCaptureScreen> createState() => _VideoCaptureState();
}

class _VideoCaptureState extends State<SphereVideoCaptureScreen>
    with WidgetsBindingObserver {
  final _video = const SphereVideoCaptureService();
  final _orientation = SphereOrientationService();
  final _history = SphereOrientationHistory(maxAgeNanos: 3000000000);
  final _pendingFrames = Queue<int>();
  final _clock = Stopwatch();

  StreamSubscription<SphereOrientation>? _orientationSubscription;
  StreamSubscription<Map<String, Object?>>? _videoSubscription;
  Timer? _refresh;
  VideoRingCoverage? _coverage;
  Camera2Initialization? _preview;
  Map<String, Object?>? _profile;
  String? _sessionId;
  Directory? _directory;
  DateTime? _createdAt;
  String? _message;
  bool _recording = false;
  bool _busy = true;
  bool _ownsCamera = false;
  bool _keepSession = false;
  bool _receivedOrientation = false;
  bool _usableGeometry = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_open());
  }

  Future<void> _open() async {
    final generation = ++_generation;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      if (!Platform.isAndroid) {
        throw UnsupportedError(
          'A captura por vídeo está disponível no Android.',
        );
      }
      if (!await const SphereCameraPermissionService().request()) {
        throw StateError('Permita o acesso à câmera para iniciar.');
      }
      if (!mounted || generation != _generation) return;
      _videoSubscription ??= _video.events().listen(
        _onVideoEvent,
        onError: (Object error) => _interrupt(_errorText(error)),
      );
      _orientationSubscription ??= _orientation.watch().listen(
        _onOrientation,
        onError: (Object error) => _interrupt(_errorText(error)),
      );
      _ownsCamera = true;
      final opened = await _video.open(widget.cameraId);
      if (!mounted || generation != _generation) return;
      final fov = opened.profile['fieldOfView'] as Map;
      _coverage = VideoRingCoverage(
        VideoRingPlan(
          (fov['horizontalFov'] as num).toDouble(),
          (fov['verticalFov'] as num).toDouble(),
        ),
      );
      _history.clear();
      _preview = opened.preview;
      _profile = opened.profile;
      _refresh ??= Timer.periodic(const Duration(milliseconds: 125), (_) {
        if (mounted && _preview != null) setState(() {});
      });
    } catch (error) {
      if (!mounted || generation != _generation) return;
      await _closeCamera();
      await _cancelStreams();
      _message = _errorText(error);
    } finally {
      if (mounted && generation == _generation) setState(() => _busy = false);
    }
  }

  void _onOrientation(SphereOrientation sample) {
    _receivedOrientation = true;
    final coverage = _coverage;
    if (coverage == null) return;
    _history.add(sample);
    if (_recording) _useExposures(sample.timestampNanos);
    coverage.updateOrientation(sample);
  }

  void _onVideoEvent(Map<String, Object?> event) {
    switch (event['type']) {
      case 'geometry' when _recording:
        final fov = event['fieldOfView'] as Map;
        try {
          _coverage = VideoRingCoverage(
            VideoRingPlan(
              (fov['horizontalFov'] as num).toDouble(),
              (fov['verticalFov'] as num).toDouble(),
            ),
          );
          _usableGeometry = true;
        } catch (_) {
          _usableGeometry = false;
          _message = 'O campo de visão durante a gravação ficou indisponível.';
        }
      case 'exposure' when _recording && _usableGeometry:
        _pendingFrames.add(event['timestampNanos'] as int);
        if (_pendingFrames.length > 96) _pendingFrames.removeFirst();
        final samples = _history.samples;
        if (samples.isNotEmpty) _useExposures(samples.last.timestampNanos);
      case 'limit' when _recording && !_busy:
        unawaited(_finish());
      case 'error':
        unawaited(
          _interrupt(event['message'] as String? ?? 'Erro na gravação.'),
        );
    }
  }

  void _useExposures(int availableThrough) {
    final coverage = _coverage!;
    while (_pendingFrames.isNotEmpty &&
        _pendingFrames.first <= availableThrough) {
      final selection = _history.select(
        _pendingFrames.removeFirst(),
        maxInterpolationGapNanos: 80000000,
      );
      if (selection == null || !selection.reliable) continue;
      final pose = VideoRingPose.fromOrientation(selection.orientation);
      if (pose != null) {
        coverage.addFrame(
          heading: pose.heading,
          pitch: pose.pitch,
          speed:
              selection.orientation.angularVelocityDegreesPerSecond ??
              double.nan,
        );
      }
    }
  }

  Future<void> _start() async {
    setState(() {
      _busy = true;
      _message = null;
    });
    final generation = _generation;
    final id = SphereSessionStore.generateSessionId();
    try {
      final directory = await widget.sessionStore.sessionDirectory(id);
      if (!mounted || generation != _generation) {
        await widget.sessionStore.deleteSession(id);
        return;
      }
      _sessionId = id;
      _directory = directory;
      _createdAt = DateTime.now().toUtc();
      _pendingFrames.clear();
      _usableGeometry = false;
      _recording = true;
      await _video.begin(directory);
      if (!mounted || generation != _generation) return;
      _clock
        ..reset()
        ..start();
    } catch (error) {
      if (!mounted || generation != _generation) return;
      _recording = false;
      _message = _errorText(error);
      final hasFiles = await _directory?.list().isEmpty == false;
      if (hasFiles) {
        _preview = null;
        await _closeCamera();
      }
      await _discard();
    } finally {
      if (mounted && generation == _generation) setState(() => _busy = false);
    }
  }

  Future<void> _finish() async {
    setState(() => _busy = true);
    final generation = _generation;
    try {
      final report = await _video.finish();
      if (!mounted || generation != _generation) return;
      _ownsCamera = false;
      _recording = false;
      _clock.stop();
      final coverage = _coverage!;
      final mask = await compute(buildVideoCoverageMask, coverage);
      if (!mounted || generation != _generation) return;
      final complete =
          _usableGeometry &&
          coverage.complete &&
          mask.$2 == 100 &&
          report['synchronizationReliable'] == true &&
          report['geometryStable'] == true;
      final id = _sessionId!;
      final directory = _directory!;
      final guidanceMask = await File(
        '${directory.path}/capture_coverage_mask.png',
      ).writeAsBytes(mask.$1);
      await guidanceMask.copy('${directory.path}/coverage_mask.png');
      final manifest = File('${directory.path}/session.json.tmp');
      await manifest.writeAsString(
        const JsonEncoder.withIndent('  ').convert({
          'schemaVersion': 2,
          'captureMode': 'video',
          'id': id,
          'createdAt': _createdAt!.toIso8601String(),
          'capturePlanId': 'video_rings',
          'videoPath': 'capture.mp4',
          'profile': _profile,
          'coverageComplete': complete,
          'guidanceMaskPercent': mask.$2,
          'coverageMaskSource': 'conservative_capture_geometry',
          'targetPitches': coverage.plan.pitches,
          'visitedAzimuthBins': coverage.bins,
          'frameCount': report['frameCount'],
        }),
        flush: true,
      );
      await manifest.rename('${directory.path}/session.json');
      if (!mounted || generation != _generation) return;
      _keepSession = true;
      widget.onCompleted(
        SphereVideoCaptureResult(
          sessionId: id,
          directory: directory,
          coverageComplete: complete,
        ),
      );
    } catch (error) {
      if (mounted && generation == _generation) {
        await _interrupt(_errorText(error));
      }
    }
  }

  Future<void> _interrupt(String message) async {
    if (!mounted) return;
    final generation = ++_generation;
    setState(() {
      _busy = true;
      _recording = false;
      _preview = null;
      _message = message;
      _receivedOrientation = false;
    });
    _clock.stop();
    await _closeCamera();
    await _cancelStreams();
    await _discard();
    if (mounted && generation == _generation) setState(() => _busy = false);
  }

  Future<void> _closeCamera() async {
    if (!_ownsCamera) return;
    _ownsCamera = false;
    await _video.close();
  }

  Future<void> _cancelStreams() async {
    await _videoSubscription?.cancel();
    await _orientationSubscription?.cancel();
    _videoSubscription = null;
    _orientationSubscription = null;
  }

  Future<void> _discard() async {
    final id = _sessionId;
    _sessionId = null;
    _directory = null;
    if (id != null && !_keepSession) {
      await widget.sessionStore.deleteSession(id);
    }
  }

  static String _errorText(Object error) => error is PlatformException
      ? error.message ?? error.code
      : error.toString();

  Future<void> _cancel() async {
    await _interrupt('Gravação cancelada.');
    if (mounted) widget.onCancelled();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if ((state == AppLifecycleState.paused ||
            state == AppLifecycleState.detached) &&
        _ownsCamera) {
      unawaited(
        _interrupt('A câmera foi interrompida. Inicie uma nova gravação.'),
      );
    }
  }

  @override
  void dispose() {
    ++_generation;
    WidgetsBinding.instance.removeObserver(this);
    _refresh?.cancel();
    unawaited(_cancelStreams());
    unawaited(_closeCamera().whenComplete(_discard));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final coverage = _coverage;
    final preview = _preview;
    final seconds = _clock.elapsed.inSeconds;
    final duration =
        '${(seconds ~/ 60).toString().padLeft(2, '0')}:${(seconds % 60).toString().padLeft(2, '0')}';
    return Scaffold(
      backgroundColor: const Color(0xff111617),
      appBar: AppBar(
        backgroundColor: const Color(0xff111617),
        foregroundColor: Colors.white,
        title: const Text('Captura em vídeo'),
        leading: IconButton(
          tooltip: 'Cancelar',
          onPressed: _busy ? null : _cancel,
          icon: const Icon(Icons.close),
        ),
        actions: [
          if (_recording)
            Padding(
              padding: const EdgeInsets.only(right: 16),
              child: Row(
                children: [
                  const Icon(
                    Icons.fiber_manual_record,
                    color: Colors.redAccent,
                    size: 14,
                  ),
                  const SizedBox(width: 8),
                  Text(duration),
                ],
              ),
            ),
        ],
      ),
      body: SafeArea(
        child: DefaultTextStyle.merge(
          style: const TextStyle(color: Colors.white),
          child: Column(
            children: [
              Expanded(
                child: ColoredBox(
                  color: Colors.black,
                  child: Center(
                    child: preview == null
                        ? (_busy
                              ? const CircularProgressIndicator()
                              : const Icon(
                                  Icons.videocam_off_outlined,
                                  color: Colors.white54,
                                  size: 40,
                                ))
                        : Stack(
                            alignment: Alignment.center,
                            children: [
                              Camera2Preview(initialization: preview),
                              const IgnorePointer(
                                child: Icon(
                                  Icons.add,
                                  color: Colors.white70,
                                  size: 32,
                                ),
                              ),
                            ],
                          ),
                  ),
                ),
              ),
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (preview != null && coverage != null)
                        _guidance(coverage),
                      if (_message != null) ...[
                        Text(
                          _message!,
                          style: const TextStyle(color: Color(0xffffb385)),
                        ),
                        const SizedBox(height: 12),
                      ],
                      if (_busy && preview != null)
                        const LinearProgressIndicator(),
                      if (!_busy && preview == null)
                        FilledButton(
                          onPressed: _open,
                          child: const Text('Tentar novamente'),
                        )
                      else if (!_recording)
                        FilledButton(
                          onPressed: _busy || !_receivedOrientation
                              ? null
                              : _start,
                          child: const Text('Começar gravação'),
                        )
                      else
                        FilledButton(
                          onPressed: _busy ? null : _finish,
                          child: Text(
                            coverage?.complete == true
                                ? 'Salvar gravação'
                                : 'Salvar diagnóstico parcial',
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _guidance(VideoRingCoverage coverage) {
    final count = coverage.plan.pitches.length;
    final ring = coverage.currentRing + 1;
    final direction = coverage.direction;
    final speed = coverage.speed;
    final instruction = coverage.complete
        ? 'Voltas concluídas'
        : !speed.isFinite
        ? 'Aguardando o giroscópio'
        : speed > VideoRingPlan.speedLimit
        ? 'Gire mais devagar'
        : !coverage.onPitch
        ? (coverage.pitch < coverage.targetPitch
              ? 'Incline para cima'
              : 'Incline para baixo')
        : direction < 0
        ? 'Gire para a esquerda ↶'
        : direction > 0
        ? 'Gire para a direita ↷'
        : 'Gire devagar em uma direção';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          instruction,
          style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w600),
        ),
        const SizedBox(height: 8),
        Text(
          'Anéis ${coverage.currentRing}/$count  •  ${coverage.complete ? '360° completos' : 'Volta $ring · ${(coverage.ringProgress * 360).round()}° de 360°'}',
        ),
        const SizedBox(height: 4),
        LinearProgressIndicator(value: coverage.ringProgress),
        const SizedBox(height: 8),
        Text(
          'Inclinação ${coverage.pitch.round()}° / ${coverage.targetPitch.round()}°   •   ${speed.isFinite ? '${speed.round()}°/s' : '—°/s'}',
        ),
        const SizedBox(height: 8),
        Semantics(
          label: 'Mapa de cobertura por azimute e inclinação',
          child: SizedBox(
            height: 56,
            child: CustomPaint(painter: _CoverageMap(coverage)),
          ),
        ),
        const SizedBox(height: 12),
      ],
    );
  }
}

class _CoverageMap extends CustomPainter {
  const _CoverageMap(this.coverage);
  final VideoRingCoverage coverage;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xff212c2e),
    );
    final paint = Paint();
    final cell = size.width / VideoRingPlan.bins;
    for (var ring = 0; ring < coverage.bins.length; ring++) {
      final y = (90 - coverage.plan.pitches[ring]) * size.height / 180;
      paint.color = const Color(0xff3d5153);
      canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
      paint.color = const Color(0xff8bd4b9);
      for (var bin = 0; bin < coverage.bins[ring].length; bin++) {
        if (coverage.bins[ring][bin]) {
          canvas.drawRect(Rect.fromLTWH(bin * cell, y - 1.5, cell, 3), paint);
        }
      }
    }
    paint.color = Colors.white;
    canvas.drawCircle(
      Offset(
        coverage.heading / 360 * size.width,
        (90 - coverage.pitch) / 180 * size.height,
      ),
      3.5,
      paint,
    );
  }

  @override
  bool shouldRepaint(_CoverageMap oldDelegate) => true;
}
