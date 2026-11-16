import 'package:flutter_test/flutter_test.dart';
import 'package:sphere_360/sphere_360.dart';

import '../tool/coverage_experiment.dart';

void main() {
  CoverageExperiment createExperiment() {
    return CoverageExperiment(
      horizontalFov: 79.10,
      verticalFov: 95.51,
      optimizationSampleCount: 256,
      candidateCount: 64,
    );
  }

  test('calcula ângulo sólido e limite inferior por área', () {
    final experiment = createExperiment();

    expect(experiment.solidAngleSteradians, greaterThan(0));
    expect(experiment.areaFraction, greaterThan(0));
    expect(experiment.areaFraction, lessThan(1));
    expect(experiment.theoreticalAreaLowerBound, greaterThan(1));
  });

  test('usa a fórmula do ângulo sólido de retângulo esférico', () {
    expect(
      rectangularPinholeSolidAngleSteradians(
        horizontalFov: 79.10,
        verticalFov: 95.51,
      ),
      closeTo(1.9634, 0.001),
    );
    expect(
      rectangularPinholeSolidAngleSteradians(
        horizontalFov: 56.28,
        verticalFov: 70.98,
      ),
      closeTo(1.1094, 0.001),
    );
  });

  test('gera as quatro estratégias com limite exato de 16 fotos', () {
    final experiment = createExperiment();
    final plans = experiment.plansFor(16);

    expect(
      plans.map((plan) => plan.strategy),
      containsAll([
        'faixas',
        'faixas_alternadas',
        'retangular',
        'otimizador_existente',
      ]),
    );
    expect(plans.where((plan) => plan.targets.length == 16).length, 4);
    expect(
      plans.every(
        (plan) =>
            plan.targets.length <= 16 &&
            plan.targets.map((target) => target.id).toSet().length ==
                plan.targets.length,
      ),
      isTrue,
    );
  });

  test('avalia deterministicamente cobertura, grafo e robustez', () {
    final experiment = createExperiment();
    final plan = experiment.plansFor(16).first;
    final first = experiment.evaluate(plan, sampleCount: 512);
    final second = experiment.evaluate(plan, sampleCount: 512);

    expect(first['coveragePercent'], second['coveragePercent']);
    expect(first['components'], second['components']);
    expect(first['robustness'], isA<Map<String, dynamic>>());
  });

  test('validação independente aceita amostragens diferentes', () {
    final experiment = createExperiment();
    final plan = experiment.plansFor(16).first;
    final validation = experiment.validateIndependently(
      plan,
      sampleCounts: const [256, 512],
    );

    expect(validation.keys, containsAll(['256', '512']));
    expect(validation['256'], isA<Map<String, dynamic>>());
  });

  test('valida o plano estruturado por projeção vetorial independente', () {
    final experiment = createExperiment();
    final plan = experiment.plansFor(16).first;
    final validation = experiment.independentProjectionValidation(
      plan,
      sampleCounts: const [256],
    );

    expect(validation['256'], isA<Map<String, dynamic>>());
    expect((validation['256']! as Map)['coveragePercent'], greaterThan(95));
  });
}
