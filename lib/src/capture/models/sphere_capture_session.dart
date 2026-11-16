import '../../orientation/sphere_orientation.dart';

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

  SphereCaptureSession({
    required this.id,
    required List<SphereCapturedFrame> frames,
    DateTime? createdAt,
    this.horizontalFov,
    this.verticalFov,
    this.sensorOrientation,
    this.cameraId,
  }) : frames = List.unmodifiable(frames),
       createdAt = createdAt ?? DateTime.now();
}
