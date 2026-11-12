import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:sphere_360/sphere_360.dart';

SphereOrientation _identity() =>
    const SphereOrientation(w: 1, x: 0, y: 0, z: 0, timestampNanos: 0);

SphereOrientation _roll(double degrees) {
  final half = degrees * math.pi / 360;
  return SphereOrientation(
    w: math.cos(half),
    x: 0,
    y: 0,
    z: -math.sin(half),
    timestampNanos: 0,
  );
}

void main() {
  test('nenhuma fotografia produz cobertura zero', () {
    final estimator = SphereCoverageEstimator(
      horizontalFov: 90,
      verticalFov: 60,
      sampleCount: 512,
    );

    final report = estimator.estimate(const []);

    expect(report.coveragePercent, 0);
    expect(report.uncoveredPercent, 100);
  });

  test('uma fotografia cobre apenas parte da esfera', () {
    final report = SphereCoverageEstimator(
      horizontalFov: 90,
      verticalFov: 60,
      sampleCount: 1024,
    ).estimate([_identity()]);

    expect(report.coverageFraction, greaterThan(0));
    expect(report.coverageFraction, lessThan(1));
  });

  test('fotografias idênticas aumentam apenas a sobreposição', () {
    final estimator = SphereCoverageEstimator(
      horizontalFov: 90,
      verticalFov: 60,
      sampleCount: 1024,
    );
    final once = estimator.estimate([_identity()]);
    final twice = estimator.estimate([_identity(), _identity()]);

    expect(twice.coveredSampleCount, once.coveredSampleCount);
    expect(twice.overlapSampleCount, twice.coveredSampleCount);
  });

  test('roll altera a máscara de uma imagem retangular', () {
    final estimator = SphereCoverageEstimator(
      horizontalFov: 100,
      verticalFov: 35,
      sampleCount: 2048,
    );

    final first = estimator.coveredSampleIndices(_identity());
    final rolled = estimator.coveredSampleIndices(_roll(45));

    expect(rolled, isNot(equals(first)));
  });

  test('cobertura não ultrapassa 100% e overlap não supera cobertura', () {
    final report = SphereCoverageEstimator(
      horizontalFov: 110,
      verticalFov: 80,
      sampleCount: 1024,
    ).estimate([_identity(), _roll(30), _roll(60)]);

    expect(report.coverageFraction, inInclusiveRange(0, 1));
    expect(
      report.overlapSampleCount,
      lessThanOrEqualTo(report.coveredSampleCount),
    );
  });

  test('amostragem próxima aos polos permanece finita', () {
    final estimator = SphereCoverageEstimator(
      horizontalFov: 80,
      verticalFov: 80,
      sampleCount: 257,
    );

    expect(
      estimator.samples.every(
        (sample) => sample.elevation.isFinite && sample.heading.isFinite,
      ),
      isTrue,
    );
  });

  test('aumentar o FOV não reduz a cobertura', () {
    final narrow = SphereCoverageEstimator(
      horizontalFov: 60,
      verticalFov: 40,
      sampleCount: 1024,
    ).estimate([_identity()]);
    final wide = SphereCoverageEstimator(
      horizontalFov: 90,
      verticalFov: 70,
      sampleCount: 1024,
    ).estimate([_identity()]);

    expect(
      wide.coverageFraction,
      greaterThanOrEqualTo(narrow.coverageFraction),
    );
  });
}
