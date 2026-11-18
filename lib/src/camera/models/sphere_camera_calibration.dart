class SphereCameraCalibration {
  const SphereCameraCalibration({
    required this.cameraId,
    this.physicalCameraIds = const [],
    this.jpegWidth,
    this.jpegHeight,
    this.horizontalFovDegrees,
    this.verticalFovDegrees,
    this.sensorWidthMm,
    this.sensorHeightMm,
    this.focalLengthsMm = const [],
    this.intrinsicCalibration = const [],
    this.distortion,
    this.activeArray,
    this.preCorrectionActiveArray,
    this.lensPoseRotation,
    this.lensPoseTranslation,
    this.lensPoseReference,
    this.distortionCorrectionAvailableModes = const [],
    this.distortionCorrectionMode = 'unknown',
    this.effectiveDistortionCorrectionMode,
    this.sensorOrientationDegrees,
    this.sensorTimestampSource,
    this.maxDigitalZoom,
    this.status = 'unverified',
    this.parametersOrigin = 'camera2_characteristics',
  });

  final String cameraId;
  final List<String> physicalCameraIds;
  final int? jpegWidth;
  final int? jpegHeight;
  final double? horizontalFovDegrees;
  final double? verticalFovDegrees;
  final double? sensorWidthMm;
  final double? sensorHeightMm;
  final List<double> focalLengthsMm;
  final List<double> intrinsicCalibration;
  final List<double>? distortion;
  final List<int>? activeArray;
  final List<int>? preCorrectionActiveArray;
  final List<double>? lensPoseRotation;
  final List<double>? lensPoseTranslation;
  final int? lensPoseReference;
  final List<int> distortionCorrectionAvailableModes;
  final String distortionCorrectionMode;
  final int? effectiveDistortionCorrectionMode;
  final int? sensorOrientationDegrees;
  final int? sensorTimestampSource;
  final double? maxDigitalZoom;
  final String status;
  final String parametersOrigin;

  Map<String, dynamic> toJson() => {
    'cameraId': cameraId,
    'physicalCameraIds': physicalCameraIds,
    'jpegWidth': jpegWidth,
    'jpegHeight': jpegHeight,
    'horizontalFovDegrees': horizontalFovDegrees,
    'verticalFovDegrees': verticalFovDegrees,
    'sensorWidthMm': sensorWidthMm,
    'sensorHeightMm': sensorHeightMm,
    'focalLengthsMm': focalLengthsMm,
    'intrinsicCalibration': intrinsicCalibration,
    'distortion': distortion,
    'activeArray': activeArray,
    'preCorrectionActiveArray': preCorrectionActiveArray,
    'lensPoseRotation': lensPoseRotation,
    'lensPoseTranslation': lensPoseTranslation,
    'lensPoseReference': lensPoseReference,
    'distortionCorrectionAvailableModes':
        distortionCorrectionAvailableModes,
    'distortionCorrectionMode': distortionCorrectionMode,
    'effectiveDistortionCorrectionMode': effectiveDistortionCorrectionMode,
    'sensorOrientationDegrees': sensorOrientationDegrees,
    'sensorTimestampSource': sensorTimestampSource,
    'maxDigitalZoom': maxDigitalZoom,
    'status': status,
    'parametersOrigin': parametersOrigin,
  };

  factory SphereCameraCalibration.fromJson(Map<String, dynamic> json) {
    List<double> doubles(String key) =>
        ((json[key] as List?) ?? const [])
            .whereType<num>()
            .map((value) => value.toDouble())
            .toList(growable: false);
    List<int> ints(String key) =>
        ((json[key] as List?) ?? const [])
            .whereType<num>()
            .map((value) => value.toInt())
            .toList(growable: false);

    return SphereCameraCalibration(
      cameraId: json['cameraId'] as String? ?? '',
      physicalCameraIds: ((json['physicalCameraIds'] as List?) ?? const [])
          .whereType<String>()
          .toList(growable: false),
      jpegWidth: (json['jpegWidth'] as num?)?.toInt(),
      jpegHeight: (json['jpegHeight'] as num?)?.toInt(),
      horizontalFovDegrees: (json['horizontalFovDegrees'] as num?)?.toDouble(),
      verticalFovDegrees: (json['verticalFovDegrees'] as num?)?.toDouble(),
      sensorWidthMm: (json['sensorWidthMm'] as num?)?.toDouble(),
      sensorHeightMm: (json['sensorHeightMm'] as num?)?.toDouble(),
      focalLengthsMm: doubles('focalLengthsMm'),
      intrinsicCalibration: doubles('intrinsicCalibration'),
      distortion: json['distortion'] == null ? null : doubles('distortion'),
      activeArray: json['activeArray'] == null ? null : ints('activeArray'),
      preCorrectionActiveArray: json['preCorrectionActiveArray'] == null
          ? null
          : ints('preCorrectionActiveArray'),
      lensPoseRotation: json['lensPoseRotation'] == null
          ? null
          : doubles('lensPoseRotation'),
      lensPoseTranslation: json['lensPoseTranslation'] == null
          ? null
          : doubles('lensPoseTranslation'),
      lensPoseReference: (json['lensPoseReference'] as num?)?.toInt(),
      distortionCorrectionAvailableModes: ints(
        'distortionCorrectionAvailableModes',
      ),
      distortionCorrectionMode:
          json['distortionCorrectionMode'] as String? ?? 'unknown',
      effectiveDistortionCorrectionMode:
          (json['effectiveDistortionCorrectionMode'] as num?)?.toInt(),
      sensorOrientationDegrees:
          (json['sensorOrientationDegrees'] as num?)?.toInt(),
      sensorTimestampSource: (json['sensorTimestampSource'] as num?)?.toInt(),
      maxDigitalZoom: (json['maxDigitalZoom'] as num?)?.toDouble(),
      status: json['status'] as String? ?? 'unverified',
      parametersOrigin:
          json['parametersOrigin'] as String? ?? 'unknown',
    );
  }
}
