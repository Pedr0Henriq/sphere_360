import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sphere_360/sphere_360.dart';

void main() {
  test('preview geometry keeps contain margins outside the image', () {
    const geometry = SphereCameraPreviewGeometry(
      width: 1920,
      height: 1080,
      quarterTurns: 0,
    );

    final rect = geometry.imageRectFor(const Size(400, 400));

    expect(rect.left, closeTo(0, 0.001));
    expect(rect.top, closeTo(87.5, 0.001));
    expect(rect.width, closeTo(400, 0.001));
    expect(rect.height, closeTo(225, 0.001));
  });

  test('preview geometry swaps dimensions after a quarter turn', () {
    const geometry = SphereCameraPreviewGeometry(
      width: 1920,
      height: 1080,
      quarterTurns: 1,
    );

    final rect = geometry.imageRectFor(const Size(400, 400));

    expect(rect.left, closeTo(87.5, 0.001));
    expect(rect.top, closeTo(0, 0.001));
    expect(rect.width, closeTo(225, 0.001));
    expect(rect.height, closeTo(400, 0.001));
  });
}
