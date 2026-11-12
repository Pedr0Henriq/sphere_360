import 'dart:async';

import 'package:camera/camera.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sphere_360/sphere_360.dart';

void main() {
  CameraDescription primaryCamera() => const CameraDescription(
    name: '0',
    lensDirection: CameraLensDirection.back,
    sensorOrientation: 90,
  );

  Map<String, dynamic> candidate({
    required String id,
    required bool back,
    required String jpeg,
    required double horizontalFov,
    required double verticalFov,
  }) {
    return {
      'id': id,
      'status': 'CHARACTERISTICS_AVAILABLE',
      'isBackCamera': back,
      'advertised': false,
      'focalLengthsMm': [2.4],
      'sensorWidthMm': 6.4,
      'sensorHeightMm': 4.8,
      'horizontalFov': horizontalFov,
      'verticalFov': verticalFov,
      'jpegSizes': [jpeg],
    };
  }

  test('classifica somente principal e uma ultrawide deduplicada', () async {
    var probes = 0;
    final service = SphereCameraDiscoveryService(
      cameraList: () async => [primaryCamera()],
      additionalCameraList: () async => [
        candidate(
          id: '1',
          back: false,
          jpeg: '3264x2448',
          horizontalFov: 79,
          verticalFov: 95,
        ),
        candidate(
          id: '2',
          back: true,
          jpeg: '1600x1200',
          horizontalFov: 78,
          verticalFov: 94,
        ),
        candidate(
          id: '3',
          back: true,
          jpeg: '3264x2448',
          horizontalFov: 79,
          verticalFov: 95,
        ),
        candidate(
          id: '4',
          back: true,
          jpeg: '2688x1512',
          horizontalFov: 80,
          verticalFov: 96,
        ),
      ],
      camera2Probe: (id) async {
        probes++;
        return id != '1';
      },
    );

    final options = await service.discover();

    expect(options.map((option) => option.label), ['Principal', 'Ultrawide']);
    expect(options.map((option) => option.id), ['0', '3']);
    expect(probes, 2);
  });

  test(
    'solicitações simultâneas compartilham a descoberta e o cache',
    () async {
      var calls = 0;
      final gate = Completer<void>();
      final service = SphereCameraDiscoveryService(
        cameraList: () async {
          calls++;
          await gate.future;
          return [primaryCamera()];
        },
        additionalCameraList: () async => const [],
      );

      final first = service.discover();
      final second = service.discover();
      expect(identical(first, second), isTrue);
      expect(calls, 1);

      gate.complete();
      await first;
      await service.discover();
      expect(calls, 1);
    },
  );
}
