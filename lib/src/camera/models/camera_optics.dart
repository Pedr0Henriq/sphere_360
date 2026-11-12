class CameraOptics {
  final String cameraId;

  final double? sensorWidthMm;
  final double? sensorHeightMm;

  final List<double> focalLengthsMm;

  final double? estimatedHorizontalFovDeg;
  final double? estimatedVerticalFovDeg;

  final int? sensorOrientationDeg;

  final List<double> intrinsicCalibration;

  final bool isLogicalMultiCamera;
  final List<String> physicalCameraIds;

  const CameraOptics({
    required this.cameraId,
    required this.sensorWidthMm,
    required this.sensorHeightMm,
    required this.focalLengthsMm,
    required this.estimatedHorizontalFovDeg,
    required this.estimatedVerticalFovDeg,
    required this.sensorOrientationDeg,
    required this.intrinsicCalibration,
    required this.isLogicalMultiCamera,
    required this.physicalCameraIds,
  });

  factory CameraOptics.fromMap(Map<String, dynamic> map) {
    return CameraOptics(
      cameraId: map['cameraId'] as String,

      sensorWidthMm: (map['sensorWidthMm'] as num?)?.toDouble(),

      sensorHeightMm: (map['sensorHeightMm'] as num?)?.toDouble(),

      focalLengthsMm: List<double>.unmodifiable(
        (map['focalLengthsMm'] as List).map(
          (value) => (value as num).toDouble(),
        ),
      ),

      estimatedHorizontalFovDeg: (map['estimatedHorizontalFovDeg'] as num?)
          ?.toDouble(),

      estimatedVerticalFovDeg: (map['estimatedVerticalFovDeg'] as num?)
          ?.toDouble(),

      sensorOrientationDeg: (map['sensorOrientationDeg'] as num?)?.toInt(),

      intrinsicCalibration: List<double>.unmodifiable(
        (map['intrinsicCalibration'] as List).map(
          (value) => (value as num).toDouble(),
        ),
      ),

      isLogicalMultiCamera: map['isLogicalMultiCamera'] as bool,

      physicalCameraIds: List<String>.unmodifiable(
        (map['physicalCameraIds'] as List).cast<String>(),
      ),
    );
  }
}
