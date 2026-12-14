// The camera ID is supplied by the camera discovery service. It is never a
// universal device-specific default.
// ignore_for_file: prefer_initializing_formals

import 'package:flutter/material.dart';

import '../models/camera2_models.dart';
import '../models/camera_optics.dart';
import '../presentation/widgets/camera2_preview.dart';
import '../services/camera_optics_service.dart';
import '../services/camera2_service.dart';
import 'sphere_camera_backend.dart';

class Camera2Backend implements SphereCameraBackend {
  Camera2Backend({required String cameraId}) : _cameraId = cameraId;

  final String _cameraId;
  final Camera2Service _service = Camera2Service();
  final CameraOpticsService _opticsService = CameraOpticsService();

  Camera2Initialization? _initialization;

  @override
  String? get cameraId => _initialization?.cameraId ?? _cameraId;

  @override
  bool get isInitialized => _service.isInitialized;

  @override
  Future<void> initialize() async {
    if (_cameraId.trim().isEmpty) {
      throw ArgumentError.value(_cameraId, 'cameraId', 'não pode ser vazio');
    }
    _initialization = await _service.initialize(_cameraId);
  }

  @override
  Future<CameraOptics> getOptics() {
    final id = cameraId;
    if (id == null || !isInitialized) {
      throw StateError('A câmera Camera2 não está inicializada.');
    }
    return _opticsService.getCameraOptics(cameraId: id);
  }

  @override
  Widget buildPreview({required int screenQuarterTurns}) {
    final initialization = _requireInitialization();
    return Camera2Preview(
      initialization: initialization,
      screenQuarterTurns: screenQuarterTurns,
    );
  }

  @override
  SphereCameraPreviewGeometry previewGeometry({
    required int screenQuarterTurns,
  }) {
    final initialization = _requireInitialization();
    final sensorTurns = (initialization.sensorOrientation ~/ 90) % 4;
    final quarterTurns = initialization.handlesCropAndRotation
        ? 0
        : normalizeQuarterTurns(sensorTurns - screenQuarterTurns);

    return SphereCameraPreviewGeometry(
      width: initialization.previewWidth.toDouble(),
      height: initialization.previewHeight.toDouble(),
      quarterTurns: quarterTurns,
    );
  }

  @override
  Future<SphereCameraPhoto> capture() async {
    final capture = await _service.takePicture();
    return SphereCameraPhoto(
      path: capture.path,
      width: capture.width,
      height: capture.height,
      sensorTimestamp: capture.sensorTimestamp,
      sensorTimestampSource: _requireInitialization().sensorTimestampSource,
      exposureTimeNanos: capture.exposureTimeNanos,
      effectiveDistortionCorrectionMode:
          capture.effectiveDistortionCorrectionMode,
    );
  }

  @override
  Future<void> dispose() async {
    _initialization = null;
    await _service.dispose();
  }

  Camera2Initialization _requireInitialization() {
    final initialization = _initialization;
    if (initialization == null || !isInitialized) {
      throw StateError('A câmera Camera2 não está inicializada.');
    }
    return initialization;
  }
}
