import 'package:flutter_test/flutter_test.dart';
import 'package:sphere_360/sphere_360.dart';

void main() {
  test('interpola orientação no instante da exposição com SLERP', () {
    final history = SphereOrientationHistory();
    history.add(const SphereOrientation(
      w: 1,
      x: 0,
      y: 0,
      z: 0,
      timestampNanos: 100,
    ));
    history.add(const SphereOrientation(
      w: 0.7071067812,
      x: 0,
      y: 0,
      z: 0.7071067812,
      timestampNanos: 200,
    ));

    final result = history.select(150);

    expect(result, isNotNull);
    expect(result!.method, 'slerp');
    expect(result.reliable, isTrue);
    expect(result.orientationTimestampNanos, 150);
    expect(result.orientation.z, closeTo(0.382683, 1e-4));
  });

  test('trata q e -q como a mesma rotação', () {
    final history = SphereOrientationHistory();
    history.add(const SphereOrientation(
      w: 1,
      x: 0,
      y: 0,
      z: 0,
      timestampNanos: 100,
    ));
    history.add(const SphereOrientation(
      w: -1,
      x: 0,
      y: 0,
      z: 0,
      timestampNanos: 200,
    ));

    final result = history.select(150);

    expect(result, isNotNull);
    expect(result!.orientation.w.abs(), closeTo(1, 1e-9));
  });

  test('usa fallback nearest quando não há amostras delimitando a exposição', () {
    final history = SphereOrientationHistory();
    history.add(const SphereOrientation(
      w: 1,
      x: 0,
      y: 0,
      z: 0,
      timestampNanos: 100,
    ));

    final result = history.select(120);

    expect(result, isNotNull);
    expect(result!.method, 'nearest');
    expect(result.reliable, isFalse);
    expect(result.deltaNanos, -20);
  });

  test('não extrapola além do intervalo máximo', () {
    final history = SphereOrientationHistory();
    history.add(const SphereOrientation(
      w: 1,
      x: 0,
      y: 0,
      z: 0,
      timestampNanos: 100,
    ));

    expect(history.select(1_000_000_000), isNull);
  });
}
