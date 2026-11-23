import 'package:flutter_test/flutter_test.dart';
import 'package:sphere_360/src/capture/guidance/sphere_capture_guide.dart';
import 'package:sphere_360/src/orientation/sphere_orientation.dart';

void main() {
  group('SphereCaptureGuide', () {
    test('deve criar os 26 alvos iniciais', () {
      final guide = SphereCaptureGuide.fromHeading(0);

      expect(guide.totalCount, 26);
      expect(guide.capturedCount, 0);
      expect(guide.progress, 0);
      expect(guide.isComplete, false);
    });

    test('deve registrar uma captura', () {
      final guide = SphereCaptureGuide.fromHeading(0);

      final target = guide.targets.first;

      guide.markCaptured(target.id);

      expect(guide.capturedCount, 1);
      expect(guide.isCaptured(target.id), true);
      expect(guide.progress, closeTo(1 / 26, 0.0001));
    });

    test('deve restaurar um alvo ao desfazer', () {
      final guide = SphereCaptureGuide.fromHeading(0);

      final target = guide.targets.first;

      guide.markCaptured(target.id);

      expect(guide.isCaptured(target.id), true);

      guide.unmarkCaptured(target.id);

      expect(guide.isCaptured(target.id), false);
      expect(guide.capturedCount, 0);
    });

    test('deve concluir após capturar todos os alvos', () {
      final guide = SphereCaptureGuide.fromHeading(0);

      for (final target in guide.targets) {
        guide.markCaptured(target.id);
      }

      expect(guide.isComplete, true);
      expect(guide.progress, 1);
    });

    test(
      'preserva orientações de um plano e rejeita roll fora da tolerância',
      () {
        const targetOrientation = SphereOrientation(
          w: 1,
          x: 0,
          y: 0,
          z: 0,
          timestampNanos: 0,
        );
        final guide = SphereCaptureGuide.fromTargets([
          const SphereCaptureTarget(
            id: 'optimized_000',
            heading: 0,
            elevation: -90,
            orientation: targetOrientation,
            rollToleranceDegrees: 10,
          ),
        ]);

        const rolled = SphereOrientation(
          w: 0.9659258263,
          x: 0,
          y: 0,
          z: 0.2588190451,
          timestampNanos: 1,
        );
        final match = guide.nearest(
          SphereCameraDirection.fromOrientation(rolled),
          orientation: rolled,
        );

        expect(match, isNotNull);
        expect(match!.errorDegrees, closeTo(0, 0.001));
        expect(match.rollErrorDegrees, closeTo(30, 0.001));
        expect(match.isAligned, isFalse);
      },
    );

    test('rejeita IDs duplicados em planos adaptados', () {
      expect(
        () => SphereCaptureGuide.fromTargets(const [
          SphereCaptureTarget(id: 'same', heading: 0, elevation: 0),
          SphereCaptureTarget(id: 'same', heading: 90, elevation: 0),
        ]),
        throwsArgumentError,
      );
    });

    test(
      'cria exatamente os 16 alvos estruturados e aplica referência inicial',
      () {
        final guide = SphereCaptureGuide.fromStructured16(initialHeading: 30);

        expect(guide.totalCount, 16);
        expect(guide.targets.map((target) => target.id).toSet().length, 16);
        expect(
          guide.targets.where((target) => target.elevation == 45).length,
          4,
        );
        expect(
          guide.targets.where((target) => target.elevation == 0).length,
          6,
        );
        expect(
          guide.targets.where((target) => target.elevation == -45).length,
          4,
        );
        expect(
          guide.targets.where((target) => target.elevation.abs() == 90).length,
          2,
        );
        expect(guide.targets.first.heading, closeTo(30, 0.0001));
        expect(
          guide.targets
              .where((target) => target.elevation == 0)
              .map((target) => target.heading)
              .toList(),
          [30, 90, 150, 210, 270, 330],
        );
      },
    );

    test('conclui o plano estruturado após 16 capturas', () {
      final guide = SphereCaptureGuide.fromStructured16(initialHeading: 0);

      for (final target in guide.targets) {
        guide.markCaptured(target.id);
      }

      expect(guide.isComplete, isTrue);
      expect(guide.capturedCount, 16);
    });

    test('guided16 cria 8 alvos centrais, 4 superiores e 4 inferiores', () {
      final guide = SphereCaptureGuide.fromGuided16(initialHeading: 30);

      expect(guide.totalCount, 16);
      expect(guide.targets.map((target) => target.id).toSet(), hasLength(16));
      expect(
        guide.targets.where((target) => target.elevation == 0),
        hasLength(8),
      );
      expect(
        guide.targets.where((target) => target.elevation == 50),
        hasLength(4),
      );
      expect(
        guide.targets.where((target) => target.elevation == -50),
        hasLength(4),
      );
      expect(guide.targets.take(8).map((target) => target.heading).toList(), [
        30,
        75,
        120,
        165,
        210,
        255,
        300,
        345,
      ]);
      expect(
        guide.targets.map((target) => target.direction.length),
        everyElement(closeTo(1, 1e-9)),
      );
    });
  });
}
