import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:sphere_360/sphere_360.dart';

Future<ui.Image> _syntheticImage() async {
  final pixels = Uint8List(8 * 4 * 4);
  for (var index = 0; index < 8 * 4; index++) {
    pixels[index * 4] = 255;
    pixels[index * 4 + 3] = 255;
  }
  final completer = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    pixels,
    8,
    4,
    ui.PixelFormat.rgba8888,
    completer.complete,
  );
  return completer.future;
}

void main() {
  test('atlas incremental começa preto e integra uma foto uma vez', () async {
    final atlas = SphereIncrementalAtlas(width: 32, height: 16);
    expect(atlas.coveragePercent, 0);

    final image = await _syntheticImage();
    const orientation = SphereOrientation(
      w: 1,
      x: 0,
      y: 0,
      z: 0,
      timestampNanos: 0,
    );

    final output = await atlas.integrate(
      image: image,
      orientation: orientation,
      horizontalFov: 90,
      verticalFov: 90,
      sourceId: 1,
    );

    expect(atlas.integratedPhotographs, 1);
    expect(atlas.coveragePercent, greaterThan(0));
    expect(atlas.coveragePercent, lessThan(100));
    expect(output.width, 32);
    expect(output.height, 16);
    image.dispose();
    output.dispose();
  });
}
