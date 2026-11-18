class SphereCameraIntrinsics {
  const SphereCameraIntrinsics({
    required this.fx,
    required this.fy,
    required this.cx,
    required this.cy,
    this.skew = 0,
  });

  final double fx;
  final double fy;
  final double cx;
  final double cy;
  final double skew;

  /// Android fornece [fx, fy, cx, cy, skew] no referencial do active array.
  factory SphereCameraIntrinsics.fromAndroid(List<double> values) {
    if (values.length < 4) {
      throw ArgumentError('Calibração intrínseca incompleta.');
    }
    return SphereCameraIntrinsics(
      fx: values[0],
      fy: values[1],
      cx: values[2],
      cy: values[3],
      skew: values.length > 4 ? values[4] : 0,
    );
  }

  SphereCameraIntrinsics scaledToImage({
    required int sourceWidth,
    required int sourceHeight,
    required int targetWidth,
    required int targetHeight,
  }) {
    final sx = targetWidth / sourceWidth;
    final sy = targetHeight / sourceHeight;
    return SphereCameraIntrinsics(
      fx: fx * sx,
      fy: fy * sy,
      cx: cx * sx,
      cy: cy * sy,
      skew: skew * sx,
    );
  }

  List<double> get matrix3x3 => [fx, skew, cx, 0, fy, cy, 0, 0, 1];
}
