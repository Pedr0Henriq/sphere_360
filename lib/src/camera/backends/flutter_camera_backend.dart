// The lens direction is intentionally kept private while remaining a named
// configuration value for callers selecting the CameraX backend.
// ignore_for_file: prefer_initializing_formals

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/camera_optics.dart';
import '../services/camera_optics_service.dart';
import 'sphere_camera_backend.dart';

class FlutterCameraBackend implements SphereCameraBackend {
  FlutterCameraBackend({
    CameraLensDirection lensDirection = CameraLensDirection.back,
  }) : _lensDirection = lensDirection;

  final CameraLensDirection _lensDirection;
  final CameraOpticsService _opticsService = CameraOpticsService();

  CameraController? _controller;
  CameraDescription? _description;
  bool _exposureLocked = false;

  @override
  String? get cameraId => _description?.name;

  @override
  bool get isInitialized => _controller?.value.isInitialized == true;

  CameraController get _activeController {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) {
      throw StateError('A câmera CameraX não está inicializada.');
    }
    return controller;
  }

  @override
  Future<void> initialize() async {
    if (isInitialized) {
      throw StateError('A câmera CameraX já está inicializada.');
    }

    final cameras = await availableCameras();
    if (cameras.isEmpty) {
      throw StateError('Nenhuma câmera encontrada.');
    }

    final description = cameras.firstWhere(
      (camera) => camera.lensDirection == _lensDirection,
      orElse: () => cameras.first,
    );

    final controller = CameraController(
      description,
      ResolutionPreset.max,
      enableAudio: false,
    );

    try {
      await controller.initialize();
      try {
        // Mantém a orientação EXIF fixa em retrato para coincidir com o
        // referencial natural fixo do quaternion emitido pelo sensor.
        await controller.lockCaptureOrientation(DeviceOrientation.portraitUp);
      } catch (_) {
        // Alguns dispositivos/emuladores não suportam lockCaptureOrientation.
      }
      _description = description;
      _controller = controller;
      _exposureLocked = false;
    } catch (_) {
      await controller.dispose();
      rethrow;
    }
  }

  @override
  Future<CameraOptics> getOptics() {
    final id = cameraId;
    if (id == null) {
      throw StateError('A câmera CameraX não está inicializada.');
    }
    return _opticsService.getCameraOptics(cameraId: id);
  }

  @override
  Widget buildPreview({required int screenQuarterTurns}) {
    return CameraPreview(_activeController);
  }

  @override
  SphereCameraPreviewGeometry previewGeometry({
    required int screenQuarterTurns,
  }) {
    final size = _activeController.value.previewSize;
    if (size == null) {
      throw StateError('A câmera CameraX não informou o tamanho do preview.');
    }

    // CameraPreview aplica a rotação da orientação do dispositivo internamente.
    // CameraPreview uses the inverse aspect ratio in portrait and rotates
    // the texture itself according to the device orientation.
    final quarterTurns = screenQuarterTurns.isOdd ? 0 : 1;
    return SphereCameraPreviewGeometry(
      width: size.width,
      height: size.height,
      quarterTurns: quarterTurns,
    );
  }

  @override
  Future<SphereCameraPhoto> capture() async {
    final controller = _activeController;
    final picture = await controller.takePicture();
    if (!_exposureLocked) {
      _exposureLocked = true;
      try {
        await controller.setExposureMode(ExposureMode.locked);
      } catch (_) {
        // Alguns dispositivos/backends podem não suportar trava de exposição.
      }
    }
    return SphereCameraPhoto(path: picture.path);
  }

  @override
  Future<void> dispose() async {
    final controller = _controller;
    _controller = null;
    _description = null;
    _exposureLocked = false;
    await controller?.dispose();
  }
}
