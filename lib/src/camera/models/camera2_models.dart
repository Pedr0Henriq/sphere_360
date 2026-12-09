class Camera2Initialization {
  const Camera2Initialization({
    required this.textureId,
    required this.cameraId,
    required this.previewWidth,
    required this.previewHeight,
    required this.sensorOrientation,
    required this.handlesCropAndRotation,
    this.sensorTimestampSource,
  });

  final int textureId;
  final String cameraId;
  final int previewWidth;
  final int previewHeight;
  final int sensorOrientation;
  final bool handlesCropAndRotation;
  final int? sensorTimestampSource;

  factory Camera2Initialization.fromMap(Map<String, dynamic> map) {
    return Camera2Initialization(
      textureId: (map['textureId'] as num).toInt(),
      cameraId: map['cameraId'] as String,
      previewWidth: (map['previewWidth'] as num).toInt(),
      previewHeight: (map['previewHeight'] as num).toInt(),
      sensorOrientation: (map['sensorOrientation'] as num).toInt(),
      handlesCropAndRotation: map['handlesCropAndRotation'] as bool? ?? false,
      sensorTimestampSource: (map['sensorTimestampSource'] as num?)?.toInt(),
    );
  }
}
