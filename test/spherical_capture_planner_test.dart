import 'package:flutter_test/flutter_test.dart';
import 'package:sphere_360/sphere_360.dart';

void main() {
  const geometry = CameraGeometry(
    horizontalFovDegrees: 79.10,
    verticalFovDegrees: 95.51,
  );

  test('amostragem Fibonacci é determinística e aproximadamente uniforme', () {
    final first = SphericalSampleSet.fibonacci(
      const SphericalSamplingConfig(sampleCount: 128),
    );
    final second = SphericalSampleSet.fibonacci(
      const SphericalSamplingConfig(sampleCount: 128),
    );

    expect(first.directions.length, 128);
    expect(first.directions.first.x, second.directions.first.x);
    expect(first.directions.last.z, second.directions.last.z);
    for (final direction in first.directions) {
      expect(direction.length, closeTo(1, 1e-9));
    }
  });

  test('projeção respeita os limites do FOV e o eixo óptico -Z', () {
    final validator = SphericalCoverageValidator(
      geometry: geometry,
      sampling: const SphericalSamplingConfig(sampleCount: 128),
    );
    const identity = SphereOrientation(
      w: 1,
      x: 0,
      y: 0,
      z: 0,
      timestampNanos: 0,
    );

    expect(
      geometry.containsGlobalDirection(
        const SphericalDirection(0, 0, -1),
        identity,
      ),
      true,
    );
    expect(
      geometry.containsGlobalDirection(
        const SphericalDirection(0, 0, 1),
        identity,
      ),
      false,
    );
    expect(validator.coverageMaskFor(identity), isNotEmpty);
  });

  test('structured16 preserva exatamente os anéis atuais', () {
    final planner = SphericalCapturePlanner(
      const SphericalCapturePlannerConfig(
        horizontalFovDegrees: 79.10,
        verticalFovDegrees: 95.51,
        sampleCount: 512,
        maximumCandidates: 100,
      ),
    );
    final plan = planner.structured16();

    expect(plan.photographCount, 16);
    expect(plan.targets.where((target) => target.elevation == 45).length, 4);
    expect(plan.targets.where((target) => target.elevation == 0).length, 6);
    expect(plan.targets.where((target) => target.elevation == -45).length, 4);
    expect(
      plan.targets.where((target) => target.elevation.abs() == 90).length,
      2,
    );
  });

  test(
    'guided16 valida a distribuição solicitada e reporta cobertura real',
    () {
      final planner = SphericalCapturePlanner(
        const SphericalCapturePlannerConfig(
          horizontalFovDegrees: 79.10,
          verticalFovDegrees: 95.51,
          sampleCount: 512,
        ),
      );
      final plan = planner.guided16(initialHeading: 17);

      expect(plan.id, 'guided16');
      expect(plan.photographCount, 16);
      expect(
        plan.targets.where((target) => target.elevation == 0),
        hasLength(8),
      );
      expect(
        plan.targets.where((target) => target.elevation == 50),
        hasLength(4),
      );
      expect(
        plan.targets.where((target) => target.elevation == -50),
        hasLength(4),
      );
      expect(plan.nominal.coveragePercent, inInclusiveRange(0, 100));
      expect(plan.robust.coveragePercent, inInclusiveRange(0, 100));
      expect(plan.overlap.connectedComponents, greaterThanOrEqualTo(1));
    },
  );

  test('compact13 produz 13 alvos na ordem planejada', () {
    final planner = SphericalCapturePlanner(
      const SphericalCapturePlannerConfig(
        horizontalFovDegrees: 79.10,
        verticalFovDegrees: 95.51,
        sampleCount: 128,
      ),
    );
    final plan = planner.compact13();

    expect(plan.photographCount, 13);
    expect(plan.targets.first.ring, 'zenith');
    expect(plan.targets[1].ring, 'upper');
    expect(plan.targets[7].ring, 'lower');
    expect(plan.targets.last.ring, 'nadir');
    expect(plan.targets.map((target) => target.id).toSet().length, 13);
  });

  test('adapta compact13 à referência inicial sem duplicar alvos', () {
    final planner = SphericalCapturePlanner(
      const SphericalCapturePlannerConfig(
        horizontalFovDegrees: 79.10,
        verticalFovDegrees: 95.51,
        sampleCount: 128,
      ),
    );
    final reference = SphereCaptureOptimizer.orientationForDirection(
      heading: 137,
      elevation: 0,
    );
    final targets = SphereCapturePlanAdapter.toSphericalTargets(
      planner.compact13(),
      referenceOrientation: reference,
    );

    expect(targets, hasLength(13));
    expect(targets.map((target) => target.id).toSet(), hasLength(13));
    expect(targets.every((target) => target.orientation != null), isTrue);
  });

  test('sobreposição idêntica cria uma aresta', () {
    final validator = SphericalCoverageValidator(
      geometry: geometry,
      sampling: const SphericalSamplingConfig(sampleCount: 256),
    );
    final orientation = SphereCaptureOptimizer.orientationForDirection(
      heading: 0,
      elevation: 0,
    );
    final analyzer = CaptureOverlapAnalyzer(validator: validator);
    final report = analyzer.analyze(
      targets: const [
        SphereCaptureTarget(id: 'a', heading: 0, elevation: 0),
        SphereCaptureTarget(id: 'b', heading: 0, elevation: 0),
      ],
      orientations: [orientation, orientation],
    );

    expect(report.edgeCount, 1);
    expect(report.connectedComponents, 1);
  });

  test('planejador é determinístico e respeita o limite', () {
    const config = SphericalCapturePlannerConfig(
      horizontalFovDegrees: 79.10,
      verticalFovDegrees: 95.51,
      sampleCount: 512,
      maximumPhotographs: 20,
      maximumCandidates: 300,
      minimumCoveragePercent: 90,
      minimumRobustCoveragePercent: 80,
    );
    final first = SphericalCapturePlanner(config).findBest();
    final second = SphericalCapturePlanner(config).findBest();

    expect(first, isNotNull);
    expect(second, isNotNull);
    expect(first!.photographCount, lessThanOrEqualTo(20));
    expect(
      first.targets.map((target) => '${target.heading}:${target.elevation}'),
      second!.targets.map((target) => '${target.heading}:${target.elevation}'),
    );
  });

  test(
    'retorna ausência de plano quando o limite torna a cobertura impossível',
    () {
      final planner = SphericalCapturePlanner(
        const SphericalCapturePlannerConfig(
          horizontalFovDegrees: 56.28,
          verticalFovDegrees: 70.98,
          sampleCount: 256,
          maximumPhotographs: 4,
          maximumCandidates: 100,
          minimumCoveragePercent: 99.5,
        ),
      );

      expect(planner.findBest(), isNull);
    },
  );

  test('perturbações independentes são determinísticas e limitadas', () {
    final geometry = const CameraGeometry(
      horizontalFovDegrees: 79.10,
      verticalFovDegrees: 95.51,
    );
    final planner = SphericalCapturePlanner(
      const SphericalCapturePlannerConfig(
        horizontalFovDegrees: 79.10,
        verticalFovDegrees: 95.51,
        sampleCount: 256,
      ),
    );
    final plan = planner.structured16();
    const config = IndependentPerturbationConfig(
      simulationCount: 10,
      sampleCount: 256,
      directionErrorDegrees: 3,
      rollErrorDegrees: 15,
      seed: 1234,
    );
    final first = SphericalIndependentRobustnessEvaluator(geometry: geometry)
        .evaluate(
          orientations: [for (final target in plan.targets) target.orientation],
          config: config,
        );
    final second = SphericalIndependentRobustnessEvaluator(geometry: geometry)
        .evaluate(
          orientations: [for (final target in plan.targets) target.orientation],
          config: config,
        );

    expect(first.meanCoveragePercent, second.meanCoveragePercent);
    expect(first.worstCoveragePercent, greaterThanOrEqualTo(0));
    expect(first.worstCoveragePercent, lessThanOrEqualTo(100));
    expect(first.maximumUncoveredSamples, greaterThanOrEqualTo(0));
  });

  test('análise de sobreposição expõe vizinhos e conexões críticas', () {
    final planner = SphericalCapturePlanner(
      const SphericalCapturePlannerConfig(
        horizontalFovDegrees: 79.10,
        verticalFovDegrees: 95.51,
        sampleCount: 256,
      ),
    );
    final plan = planner.structured16();

    expect(plan.overlap.neighborCounts.length, 16);
    expect(plan.overlap.criticalPairs, isA<List<String>>());
    expect(
      plan.overlap.pairs.every((pair) => pair.sharedAreaSteradians >= 0),
      true,
    );
  });

  test('croppedToAspect reduz FOV horizontal quando sensor 4:3 captura em 9:16', () {
    const sensor43Portrait = CameraGeometry(
      horizontalFovDegrees: 52.0,
      verticalFovDegrees: 65.0,
    );
    final cropped169 = sensor43Portrait.croppedToAspect(9 / 16);

    expect(cropped169.verticalFovDegrees, closeTo(65.0, 1e-6));
    expect(cropped169.horizontalFovDegrees, closeTo(39.43, 0.2));
    // Mesmo aspect ratio preserva o FOV original.
    final unchanged = sensor43Portrait.croppedToAspect(3 / 4);
    expect(unchanged.horizontalFovDegrees, closeTo(52.0, 1.0));
  });

  test('modo horizontal gera anel único rápido adaptado ao FOV', () {
    final plan = computeCapturePlanInIsolate(
      const CapturePlanRequest(
        horizontalFov: 60.0,
        verticalFov: 75.0,
        angularToleranceDegrees: 5.0,
        initialHeading: 90.0,
        useGuided16: true,
        mode: SphereCaptureMode.horizontal,
      ),
    );

    expect(plan, isNotNull);
    expect(plan!.planId, 'horizontal_8');
    expect(plan.targets.length, 8);
    expect(plan.targets.every((t) => t.elevation == 0), isTrue);
    expect(plan.targets.first.heading, closeTo(90.0, 1e-6));
  });

  test('planejador analítico resolve lente estreita (Moto G8) rapidamente', () {
    final sw = Stopwatch()..start();
    final narrow = computeCapturePlanInIsolate(
      const CapturePlanRequest(
        horizontalFov: 52.0,
        verticalFov: 65.0,
        angularToleranceDegrees: 5.0,
        initialHeading: 0.0,
        useGuided16: true,
        mode: SphereCaptureMode.fullSphere,
      ),
    );
    final veryNarrow = computeCapturePlanInIsolate(
      const CapturePlanRequest(
        horizontalFov: 39.5,
        verticalFov: 65.0,
        angularToleranceDegrees: 5.0,
        initialHeading: 0.0,
        useGuided16: true,
        mode: SphereCaptureMode.fullSphere,
      ),
    );
    sw.stop();

    expect(narrow, isNotNull);
    expect(narrow!.targets.length, inInclusiveRange(16, 48));
    expect(narrow.nominalCoveragePercent!, greaterThanOrEqualTo(98.5));
    expect(veryNarrow, isNotNull);
    expect(veryNarrow!.targets.length, inInclusiveRange(20, 48));
    expect(veryNarrow.nominalCoveragePercent!, greaterThanOrEqualTo(98.5));
    expect(sw.elapsedMilliseconds, lessThan(500));
  });

  test('seleciona guided16 em lente ultrawide e anéis sem buraco em lente 56x71', () {
    final ultrawide = computeCapturePlanInIsolate(
      const CapturePlanRequest(
        horizontalFov: 78.0,
        verticalFov: 96.0,
        angularToleranceDegrees: 5.0,
        initialHeading: 0.0,
        useGuided16: true,
        mode: SphereCaptureMode.fullSphere,
      ),
    );
    expect(ultrawide, isNotNull);
    expect(ultrawide!.planId, 'guided16');
    expect(ultrawide.toGuide().targets.length, 16);
    expect(ultrawide.nominalCoveragePercent!, greaterThanOrEqualTo(99.0));

    final standardAndroid = computeCapturePlanInIsolate(
      const CapturePlanRequest(
        horizontalFov: 56.0,
        verticalFov: 71.0,
        angularToleranceDegrees: 5.0,
        initialHeading: 0.0,
        useGuided16: true,
        mode: SphereCaptureMode.fullSphere,
      ),
    );
    expect(standardAndroid, isNotNull);
    expect(standardAndroid!.toGuide().targets.length, inInclusiveRange(16, 24));
    expect(standardAndroid.nominalCoveragePercent!, greaterThanOrEqualTo(98.5));

    final narrowLens = computeCapturePlanInIsolate(
      const CapturePlanRequest(
        horizontalFov: 50.0,
        verticalFov: 64.0,
        angularToleranceDegrees: 5.0,
        initialHeading: 0.0,
        useGuided16: true,
        mode: SphereCaptureMode.fullSphere,
      ),
    );
    expect(narrowLens, isNotNull);
    expect(narrowLens!.planId, isNot('guided16'));
    expect(narrowLens.toGuide().targets.length, greaterThan(16));
    expect(narrowLens.nominalCoveragePercent!, greaterThanOrEqualTo(98.5));
  });
}
