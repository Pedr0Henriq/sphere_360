class Camera2Initialization {
  const Camera2Initialization({
    required this.textureId,
    required this.cameraId,
    required this.previewWidth,
    required this.previewHeight,
    required this.sensorOrientation,
    required this.handlesCropAndRotation,
    this.sensorTimestampSource,
    this.jpegWidth,
    this.jpegHeight,
  });

  final int textureId;
  final String cameraId;
  final int previewWidth;
  final int previewHeight;
  final int sensorOrientation;
  final bool handlesCropAndRotation;
  final int? sensorTimestampSource;
  final int? jpegWidth;
  final int? jpegHeight;

  factory Camera2Initialization.fromMap(Map<String, dynamic> map) {
    return Camera2Initialization(
      textureId: (map['textureId'] as num).toInt(),
      cameraId: map['cameraId'] as String,
      previewWidth: (map['previewWidth'] as num).toInt(),
      previewHeight: (map['previewHeight'] as num).toInt(),
      sensorOrientation: (map['sensorOrientation'] as num).toInt(),
      handlesCropAndRotation: map['handlesCropAndRotation'] as bool? ?? false,
      sensorTimestampSource: (map['sensorTimestampSource'] as num?)?.toInt(),
      jpegWidth: (map['jpegWidth'] as num?)?.toInt(),
      jpegHeight: (map['jpegHeight'] as num?)?.toInt(),
    );
  }
}

class Camera2Capture {
  const Camera2Capture({
    required this.cameraId,
    required this.path,
    required this.width,
    required this.height,
    this.sensorTimestamp,
    this.exposureTimeNanos,
    this.effectiveDistortionCorrectionMode,
  });

  final String cameraId;
  final String path;
  final int width;
  final int height;
  final int? sensorTimestamp;
  final int? exposureTimeNanos;
  final int? effectiveDistortionCorrectionMode;

  factory Camera2Capture.fromMap(Map<String, dynamic> map) {
    return Camera2Capture(
      cameraId: map['cameraId'] as String,
      path: map['path'] as String,
      width: (map['width'] as num).toInt(),
      height: (map['height'] as num).toInt(),
      sensorTimestamp: (map['sensorTimestamp'] as num?)?.toInt(),
      exposureTimeNanos: (map['exposureTimeNanos'] as num?)?.toInt(),
      effectiveDistortionCorrectionMode:
          (map['effectiveDistortionCorrectionMode'] as num?)?.toInt(),
    );
  }
}
