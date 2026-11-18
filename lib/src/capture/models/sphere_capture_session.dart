import '../../orientation/sphere_orientation.dart';
import '../../camera/models/sphere_camera_calibration.dart';

class SphereCapturedFrame {
  final String path;
  final DateTime capturedAt;

  final String? targetId;
  final SphereOrientation? orientation;
  final String? cameraId;
  final int? imageWidth;
  final int? imageHeight;
  final int? sensorTimestamp;
  final int? sensorTimestampSource;
  final int? effectiveDistortionCorrectionMode;
  final int? orientationTimestampNanos;
  final int? orientationDeltaNanos;
  final String? orientationSyncMethod;
  final bool? orientationSyncReliable;

  const SphereCapturedFrame({
    required this.path,
    required this.capturedAt,
    this.targetId,
    this.orientation,
    this.cameraId,
    this.imageWidth,
    this.imageHeight,
    this.sensorTimestamp,
    this.sensorTimestampSource,
    this.effectiveDistortionCorrectionMode,
    this.orientationTimestampNanos,
    this.orientationDeltaNanos,
    this.orientationSyncMethod,
    this.orientationSyncReliable,
  });
}

class SphereCaptureSession {
  final String id;
  final List<SphereCapturedFrame> frames;
  final DateTime createdAt;
  final double? horizontalFov;
  final double? verticalFov;
  final int? sensorOrientation;
  final String? cameraId;
  final String? capturePlanId;
  final SphereCameraCalibration? cameraCalibration;

  SphereCaptureSession({
    required this.id,
    required List<SphereCapturedFrame> frames,
    DateTime? createdAt,
    this.horizontalFov,
    this.verticalFov,
    this.sensorOrientation,
    this.cameraId,
    this.capturePlanId,
    this.cameraCalibration,
  }) : frames = List.unmodifiable(frames),
       createdAt = createdAt ?? DateTime.now();
}
