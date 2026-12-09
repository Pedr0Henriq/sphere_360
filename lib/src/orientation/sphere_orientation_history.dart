import 'dart:math' as math;

import 'sphere_orientation.dart';

/// Resultado da associação entre uma orientação e o instante da exposição.
class SphereOrientationSelection {
  const SphereOrientationSelection({
    required this.orientation,
    required this.orientationTimestampNanos,
    required this.deltaNanos,
    required this.method,
    required this.reliable,
  });

  final SphereOrientation orientation;
  final int orientationTimestampNanos;
  final int deltaNanos;
  final String method;
  final bool reliable;
}

/// Histórico limitado de orientações para sincronização com a câmera.
class SphereOrientationHistory {
  SphereOrientationHistory({
    this.maxSamples = 96,
    this.maxAgeNanos = 2 * 1000 * 1000 * 1000,
  });

  final int maxSamples;
  final int maxAgeNanos;
  final List<SphereOrientation> _samples = [];

  List<SphereOrientation> get samples => List.unmodifiable(_samples);

  void clear() => _samples.clear();

  void add(SphereOrientation sample) {
    if (!sample.timestampNanos.isNegative) {
      _samples.add(_normalize(sample));
      _samples.sort((a, b) => a.timestampNanos.compareTo(b.timestampNanos));
      while (_samples.length > maxSamples) {
        _samples.removeAt(0);
      }
      final newest = _samples.last.timestampNanos;
      _samples.removeWhere(
        (item) => newest - item.timestampNanos > maxAgeNanos,
      );
    }
  }

  SphereOrientationSelection? select(
    int exposureTimestampNanos, {
    int maxInterpolationGapNanos = 250 * 1000 * 1000,
  }) {
    if (_samples.isEmpty || exposureTimestampNanos <= 0) return null;

    for (var index = 0; index < _samples.length - 1; index++) {
      final before = _samples[index];
      final after = _samples[index + 1];
      if (before.timestampNanos > exposureTimestampNanos ||
          after.timestampNanos < exposureTimestampNanos) {
        continue;
      }
      final gap = after.timestampNanos - before.timestampNanos;
      if (gap <= 0 || gap > maxInterpolationGapNanos) return null;
      final fraction = (exposureTimestampNanos - before.timestampNanos) / gap;
      return SphereOrientationSelection(
        orientation: _slerp(before, after, fraction),
        orientationTimestampNanos: exposureTimestampNanos,
        deltaNanos: 0,
        method: 'slerp',
        reliable: true,
      );
    }

    SphereOrientation? nearest;
    var nearestDelta = 1 << 62;
    for (final sample in _samples) {
      final delta = (sample.timestampNanos - exposureTimestampNanos).abs();
      if (delta < nearestDelta) {
        nearest = sample;
        nearestDelta = delta;
      }
    }
    if (nearest == null || nearestDelta > maxInterpolationGapNanos) {
      return null;
    }
    return SphereOrientationSelection(
      orientation: nearest,
      orientationTimestampNanos: nearest.timestampNanos,
      deltaNanos: nearest.timestampNanos - exposureTimestampNanos,
      method: 'nearest',
      reliable: false,
    );
  }

  static SphereOrientation _slerp(
    SphereOrientation first,
    SphereOrientation second,
    double fraction,
  ) {
    final a = _normalize(first);
    var b = _normalize(second);
    final firstSpeed = a.angularVelocityDegreesPerSecond;
    final secondSpeed = b.angularVelocityDegreesPerSecond;
    final speed = firstSpeed != null && secondSpeed != null
        ? firstSpeed + fraction * (secondSpeed - firstSpeed)
        : null;
    var dot = a.w * b.w + a.x * b.x + a.y * b.y + a.z * b.z;
    if (dot < 0) {
      b = SphereOrientation(
        w: -b.w,
        x: -b.x,
        y: -b.y,
        z: -b.z,
        timestampNanos: b.timestampNanos,
      );
      dot = -dot;
    }
    dot = dot.clamp(-1.0, 1.0).toDouble();

    if (dot > 0.9995) {
      return _normalize(
        SphereOrientation(
          w: a.w + fraction * (b.w - a.w),
          x: a.x + fraction * (b.x - a.x),
          y: a.y + fraction * (b.y - a.y),
          z: a.z + fraction * (b.z - a.z),
          angularVelocityDegreesPerSecond: speed,
          timestampNanos:
              (first.timestampNanos +
                      ((second.timestampNanos - first.timestampNanos) *
                          fraction))
                  .round(),
        ),
      );
    }

    final theta = math.acos(dot);
    final sine = math.sin(theta);
    final firstWeight = math.sin((1 - fraction) * theta) / sine;
    final secondWeight = math.sin(fraction * theta) / sine;
    return _normalize(
      SphereOrientation(
        w: firstWeight * a.w + secondWeight * b.w,
        x: firstWeight * a.x + secondWeight * b.x,
        y: firstWeight * a.y + secondWeight * b.y,
        z: firstWeight * a.z + secondWeight * b.z,
        angularVelocityDegreesPerSecond: speed,
        timestampNanos:
            (first.timestampNanos +
                    ((second.timestampNanos - first.timestampNanos) * fraction))
                .round(),
      ),
    );
  }

  static SphereOrientation _normalize(SphereOrientation value) {
    final norm = math.sqrt(
      value.w * value.w +
          value.x * value.x +
          value.y * value.y +
          value.z * value.z,
    );
    if (norm < 1e-12) throw StateError('Quaternion inválido.');
    return SphereOrientation(
      w: value.w / norm,
      x: value.x / norm,
      y: value.y / norm,
      z: value.z / norm,
      timestampNanos: value.timestampNanos,
      angularVelocityDegreesPerSecond: value.angularVelocityDegreesPerSecond,
    );
  }
}
