import 'dart:io';

import 'package:flutter/services.dart';

import '../../camera/models/camera2_models.dart';

/// A persisted Android video session and its acquisition status.
class SphereVideoCaptureResult {
  const SphereVideoCaptureResult({
    required this.sessionId,
    required this.directory,
    required this.coverageComplete,
  });

  final String sessionId;
  final Directory directory;
  final bool coverageComplete;
}

/// Queries the Android Camera2 inventory for video without opening a stream.
/// The reported stream capabilities must be verified with a real recording.
class SphereVideoCaptureService {
  const SphereVideoCaptureService();

  static const _channel = MethodChannel('sphere_360');
  static const _events = EventChannel('sphere_360/video_events');

  Future<List<Map<String, Object?>>> diagnoseCameras() async {
    if (!Platform.isAndroid) {
      throw UnsupportedError('Diagnóstico de vídeo disponível no Android.');
    }
    final values = await _channel.invokeListMethod<Map>('inspectVideoCameras');
    return values!.map((entry) => Map<String, Object?>.from(entry)).toList();
  }

  /// Sequential offline decode and keyframe diagnostics for a saved capture.
  Future<Map<String, Object?>> analyze(Directory sessionDirectory) async =>
      (await _channel.invokeMapMethod<String, Object?>('analyzeVideoCapture', {
        'sessionDirectory': sessionDirectory.path,
      }))!;

  Stream<double> get analysisProgress => events()
      .where((event) => event['type'] == 'analysis')
      .map((event) => (event['fraction'] as num).toDouble());

  Future<void> cancelAnalysis() =>
      _channel.invokeMethod<void>('cancelVideoAnalysis');

  Stream<Map<String, Object?>> events() => _events.receiveBroadcastStream().map(
    (event) => Map<String, Object?>.from(event as Map),
  );

  Future<({Camera2Initialization preview, Map<String, Object?> profile})> open(
    String? cameraId,
  ) async {
    final profile = (await _channel.invokeMapMethod<String, Object?>(
      'openVideoCamera',
      {'cameraId': cameraId},
    ))!;
    return (preview: Camera2Initialization.fromMap(profile), profile: profile);
  }

  Future<void> begin(Directory directory) => _channel.invokeMethod<void>(
    'beginVideoCapture',
    {'sessionDirectory': directory.path},
  );

  Future<Map<String, Object?>> finish() async =>
      (await _channel.invokeMapMethod<String, Object?>('finishVideoCapture'))!;

  Future<void> close() => _channel.invokeMethod<void>('closeVideoCamera');
}
