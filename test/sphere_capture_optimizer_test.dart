import 'package:flutter_test/flutter_test.dart';
import 'package:sphere_360/sphere_360.dart';

SphereOrientation _identity() =>
    const SphereOrientation(w: 1, x: 0, y: 0, z: 0, timestampNanos: 0);

SphereOrientation _opposite() =>
    const SphereOrientation(w: 0, x: 0, y: 1, z: 0, timestampNanos: 0);

void main() {
  test('convenção de orientação preserva direções conhecidas', () {
    final down = SphereCameraDirection.fromOrientation(_identity());
    expect(down.elevation, closeTo(-90, 0.0001));

    const rightRotation = SphereOrientation(
      w: 0.70710678118,
      x: 0,
      y: -0.70710678118,
      z: 0,
      timestampNanos: 0,
    );
    final right = SphereCameraDirection.fromOrientation(rightRotation);
    expect(right.heading, closeTo(90, 0.0001));
    expect(right.elevation, closeTo(0, 0.0001));
  });

  test('orientationForDirection mantém câmera em pé em todos os azimutes', () {
    for (final heading in [0.0, 90.0, 180.0, 270.0]) {
      final q = SphereCaptureOptimizer.orientationForDirection(
        heading: heading,
        elevation: 0,
      );
      final dir = SphereCameraDirection.fromOrientation(q);
      expect(dir.heading, closeTo(heading, 0.001));
      expect(dir.elevation, closeTo(0, 0.001));
      // Componente Z do eixo +Y local da câmera rotacionado para o mundo:
      // 2*(y*z + w*x) -> deve ser +1.0 (câmera vertical, sem roll espúrio).
      final upZ = 2 * (q.y * q.z + q.w * q.x);
      expect(upZ, closeTo(1.0, 0.001));
    }
  });

  SphereCaptureOptimizer createOptimizer() {
    return SphereCaptureOptimizer(
      horizontalFov: 79.10,
      verticalFov: 95.51,
      desiredOverlap: 0.20,
      sampleCount: 256,
      candidateCount: 96,
    );
  }

  test('otimizador é determinístico e respeita o limite', () {
    final first = createOptimizer().optimize(maximumPhotographs: 16);
    final second = createOptimizer().optimize(maximumPhotographs: 16);

    expect(first.targetCount, lessThanOrEqualTo(16));
    expect(first.targetCount, second.targetCount);
    expect(
      first.targets.map((target) => target.id),
      orderedEquals(second.targets.map((target) => target.id)),
    );
    expect(first.report.coverageFraction, second.report.coverageFraction);
  });

  test('comparação retorna os limites solicitados', () {
    final plans = createOptimizer().compare();

    expect(
      plans.map((plan) => plan.requestedMaximum),
      orderedEquals([16, 20, 24, 28, 36]),
    );
    expect(
      plans.every((plan) => plan.targetCount <= plan.requestedMaximum),
      isTrue,
    );
    expect(
      plans.every(
        (plan) =>
            plan.targets.map((target) => target.id).toSet().length ==
            plan.targetCount,
      ),
      isTrue,
    );
  });

  test('grafo identifica pares idênticos como uma aresta', () {
    final optimizer = SphereCaptureOptimizer(
      horizontalFov: 90,
      verticalFov: 60,
      sampleCount: 512,
      candidateCount: 32,
      minimumPairOverlap: 0.5,
    );
    final graph = optimizer.analyzeGraph(
      targets: const [
        SphereCaptureTarget(id: 'a', heading: 0, elevation: -90),
        SphereCaptureTarget(id: 'b', heading: 0, elevation: -90),
      ],
      orientations: [_identity(), _identity()],
    );

    expect(graph.vertexCount, 2);
    expect(graph.edgeCount, 1);
    expect(graph.connectedComponents, 1);
    expect(graph.pairs.single.sharedOverSmaller, 1);
  });

  test(
    'grafo identifica fotografias sem interseção como componentes separados',
    () {
      final optimizer = SphereCaptureOptimizer(
        horizontalFov: 40,
        verticalFov: 30,
        sampleCount: 1024,
        candidateCount: 32,
        minimumPairOverlap: 0.1,
      );
      final graph = optimizer.analyzeGraph(
        targets: const [
          SphereCaptureTarget(id: 'front', heading: 0, elevation: -90),
          SphereCaptureTarget(id: 'back', heading: 0, elevation: 90),
        ],
        orientations: [_identity(), _opposite()],
      );

      expect(graph.edgeCount, 0);
      expect(graph.connectedComponents, 2);
      expect(graph.isolatedIds, containsAll(<String>['front', 'back']));
      expect(graph.maximumDisconnectedOverlap, 0);
    },
  );

  test('validação independente usa amostragem diferente', () {
    final optimizer = createOptimizer();
    final plan = optimizer.optimize(maximumPhotographs: 16);
    final validations = optimizer.validate(
      plan,
      sampleCounts: const [1024, 4096],
    );

    expect(validations.map((item) => item.sampleCount), [1024, 4096]);
    expect(validations.every((item) => item.report.sampleCount > 0), isTrue);
  });
}
