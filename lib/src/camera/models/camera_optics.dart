import 'sphere_camera_calibration.dart';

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
  final List<double>? distortion;
  final List<int>? activeArray;
  final List<int>? preCorrectionActiveArray;
  final List<double>? lensPoseRotation;
  final List<double>? lensPoseTranslation;
  final int? lensPoseReference;
  final List<int> distortionCorrectionAvailableModes;
  final String distortionCorrectionMode;
  final int? sensorTimestampSource;
  final double? maxDigitalZoom;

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
    this.distortion,
    this.activeArray,
    this.preCorrectionActiveArray,
    this.lensPoseRotation,
    this.lensPoseTranslation,
    this.lensPoseReference,
    this.distortionCorrectionAvailableModes = const [],
    this.distortionCorrectionMode = 'unknown',
    this.sensorTimestampSource,
    this.maxDigitalZoom,
  });

  factory CameraOptics.fromMap(Map<String, dynamic> map) {
    return CameraOptics(
      cameraId: map['cameraId'] as String,
      sensorWidthMm: (map['sensorWidthMm'] as num?)?.toDouble(),
      sensorHeightMm: (map['sensorHeightMm'] as num?)?.toDouble(),
      focalLengthsMm: _doubleList(map['focalLengthsMm']),
      estimatedHorizontalFovDeg:
          (map['estimatedHorizontalFovDeg'] as num?)?.toDouble(),
      estimatedVerticalFovDeg:
          (map['estimatedVerticalFovDeg'] as num?)?.toDouble(),
      sensorOrientationDeg: (map['sensorOrientationDeg'] as num?)?.toInt(),
      intrinsicCalibration: _doubleList(map['intrinsicCalibration']),
      isLogicalMultiCamera: map['isLogicalMultiCamera'] as bool? ?? false,
      physicalCameraIds: ((map['physicalCameraIds'] as List?) ?? const [])
          .whereType<String>()
          .toList(growable: false),
      distortion: _doubleListOrNull(map['distortion']),
      activeArray: _intListOrNull(map['activeArray']),
      preCorrectionActiveArray: _intListOrNull(
        map['preCorrectionActiveArray'],
      ),
      lensPoseRotation: _doubleListOrNull(map['lensPoseRotation']),
      lensPoseTranslation: _doubleListOrNull(map['lensPoseTranslation']),
      lensPoseReference: (map['lensPoseReference'] as num?)?.toInt(),
      distortionCorrectionAvailableModes:
          _intList(map['distortionCorrectionAvailableModes']),
      distortionCorrectionMode:
          map['distortionCorrectionMode'] as String? ?? 'unknown',
      sensorTimestampSource: (map['sensorTimestampSource'] as num?)?.toInt(),
      maxDigitalZoom: (map['maxDigitalZoom'] as num?)?.toDouble(),
    );
  }

  SphereCameraCalibration toCalibration({
    int? jpegWidth,
    int? jpegHeight,
    int? effectiveDistortionCorrectionMode,
  }) {
    final hasUsefulData = intrinsicCalibration.length >= 4 || distortion != null;
    return SphereCameraCalibration(
      cameraId: cameraId,
      physicalCameraIds: physicalCameraIds,
      jpegWidth: jpegWidth,
      jpegHeight: jpegHeight,
      horizontalFovDegrees: estimatedHorizontalFovDeg,
      verticalFovDegrees: estimatedVerticalFovDeg,
      sensorWidthMm: sensorWidthMm,
      sensorHeightMm: sensorHeightMm,
      focalLengthsMm: focalLengthsMm,
      intrinsicCalibration: intrinsicCalibration,
      distortion: distortion,
      activeArray: activeArray,
      preCorrectionActiveArray: preCorrectionActiveArray,
      lensPoseRotation: lensPoseRotation,
      lensPoseTranslation: lensPoseTranslation,
      lensPoseReference: lensPoseReference,
      distortionCorrectionAvailableModes: distortionCorrectionAvailableModes,
      distortionCorrectionMode: distortionCorrectionMode,
      effectiveDistortionCorrectionMode: effectiveDistortionCorrectionMode,
      sensorOrientationDegrees: sensorOrientationDeg,
      sensorTimestampSource: sensorTimestampSource,
      maxDigitalZoom: maxDigitalZoom,
      status: hasUsefulData ? 'available_unverified' : 'unverified',
    );
  }
}

List<double> _doubleList(Object? value) =>
    (value as List? ?? const [])
        .whereType<num>()
        .map((item) => item.toDouble())
        .toList(growable: false);

List<double>? _doubleListOrNull(Object? value) =>
    value == null ? null : _doubleList(value);

List<int> _intList(Object? value) =>
    (value as List? ?? const [])
        .whereType<num>()
        .map((item) => item.toInt())
        .toList(growable: false);

List<int>? _intListOrNull(Object? value) =>
    value == null ? null : _intList(value);
