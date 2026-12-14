import 'package:flutter/material.dart';

import '../models/camera_optics.dart';

enum SphereCameraBackendKind { cameraX, camera2 }

class SphereCameraPhoto {
  const SphereCameraPhoto({
    required this.path,
    this.width,
    this.height,
    this.sensorTimestamp,
    this.sensorTimestampSource,
    this.exposureTimeNanos,
    this.effectiveDistortionCorrectionMode,
  });

  final String path;
  final int? width;
  final int? height;
  final int? sensorTimestamp;
  final int? sensorTimestampSource;
  final int? exposureTimeNanos;
  final int? effectiveDistortionCorrectionMode;
}

class SphereCameraPreviewGeometry {
  const SphereCameraPreviewGeometry({
    required this.width,
    required this.height,
    required this.quarterTurns,
    this.fit = BoxFit.contain,
  });

  final double width;
  final double height;
  final int quarterTurns;
  final BoxFit fit;

  Size get displayedSize =>
      quarterTurns.isOdd ? Size(height, width) : Size(width, height);

  Rect imageRectFor(Size viewport) {
    final fitted = applyBoxFit(fit, displayedSize, viewport);
    final destination = Alignment.center.inscribe(
      fitted.destination,
      Offset.zero & viewport,
    );
    return destination;
  }
}

abstract interface class SphereCameraBackend {
  String? get cameraId;

  bool get isInitialized;

  Future<void> initialize();

  Future<CameraOptics> getOptics();

  Widget buildPreview({required int screenQuarterTurns});

  SphereCameraPreviewGeometry previewGeometry({
    required int screenQuarterTurns,
  });

  Future<SphereCameraPhoto> capture();

  Future<void> dispose();
}

int normalizeQuarterTurns(int turns) => (turns % 4 + 4) % 4;
