import 'package:flutter_test/flutter_test.dart';
import 'package:sphere_360/sphere_360.dart';

void main() {
  test('constrói matriz intrínseca Android e escala para o JPEG', () {
    const intrinsics = SphereCameraIntrinsics(
      fx: 1000,
      fy: 1100,
      cx: 500,
      cy: 400,
      skew: 2,
    );
    final scaled = intrinsics.scaledToImage(
      sourceWidth: 1000,
      sourceHeight: 800,
      targetWidth: 2000,
      targetHeight: 1600,
    );

    expect(scaled.matrix3x3, [2000, 4, 1000, 0, 2200, 800, 0, 0, 1]);
  });

  test('calibração opcional é compatível com JSON antigo e novo', () {
    const calibration = SphereCameraCalibration(
      cameraId: '3',
      intrinsicCalibration: [1000, 1000, 500, 400],
      distortion: [0.1, 0.01, 0, 0, 0],
      status: 'available_unverified',
    );

    final restored = SphereCameraCalibration.fromJson(calibration.toJson());
    final old = SphereCameraCalibration.fromJson(const {'cameraId': '0'});

    expect(restored.cameraId, '3');
    expect(restored.distortion, hasLength(5));
    expect(old.cameraId, '0');
    expect(old.status, 'unverified');
  });
}
