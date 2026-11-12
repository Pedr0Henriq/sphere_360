import 'package:flutter/services.dart';

import '../models/camera2_models.dart';

class Camera2Service {
  Camera2Service({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('sphere_360');

  final MethodChannel _channel;
  bool _initialized = false;

  bool get isInitialized => _initialized;

  Future<Camera2Initialization> initialize(String cameraId) async {
    if (_initialized) {
      throw StateError('A câmera Camera2 já está inicializada.');
    }

    final response = await _channel.invokeMapMethod<String, dynamic>(
      'startCamera2',
      {'cameraId': cameraId},
    );

    if (response == null) {
      throw StateError('O Android não retornou os dados da câmera Camera2.');
    }

    final initialization = Camera2Initialization.fromMap(response);
    _initialized = true;
    return initialization;
  }

  Future<Camera2Capture> takePicture() async {
    if (!_initialized) {
      throw StateError('A câmera Camera2 não está inicializada.');
    }

    final response = await _channel.invokeMapMethod<String, dynamic>(
      'captureCamera2',
    );

    if (response == null) {
      throw StateError('O Android não retornou a fotografia Camera2.');
    }

    return Camera2Capture.fromMap(response);
  }

  Future<void> dispose() async {
    if (!_initialized) return;

    try {
      await _channel.invokeMethod<void>('stopCamera2');
    } finally {
      _initialized = false;
    }
  }
}
