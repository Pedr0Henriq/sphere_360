import 'dart:math' as math;

import '../../orientation/sphere_orientation.dart';
import '../planning/camera_geometry.dart';

const _degrees = 180.0 / math.pi;
const _radians = math.pi / 180.0;

class SphereCameraDirection {
  final double heading;
  final double elevation;

  const SphereCameraDirection({required this.heading, required this.elevation});

  factory SphereCameraDirection.fromOrientation(SphereOrientation orientation) {
    final norm = math.sqrt(
      orientation.w * orientation.w +
          orientation.x * orientation.x +
          orientation.y * orientation.y +
          orientation.z * orientation.z,
    );

    if (norm < 1e-8) {
      throw StateError('Quaternion inválido.');
    }

    final w = orientation.w / norm;
    final x = orientation.x / norm;
    final y = orientation.y / norm;
    final z = orientation.z / norm;

    // Rotaciona o vetor (0, 0, -1), correspondente
    // à direção aproximada da câmera traseira.
    final dx = -2 * (x * z + w * y);
    final dy = -2 * (y * z - w * x);
    final dz = -1 + 2 * (x * x + y * y);

    final heading = (math.atan2(dx, dy) * _degrees + 360) % 360;

    final elevation = math.asin(dz.clamp(-1.0, 1.0).toDouble()) * _degrees;

    return SphereCameraDirection(heading: heading, elevation: elevation);
  }

  double angularDistanceTo(SphereCaptureTarget target) {
    final a = elevation * _radians;
    final b = target.elevation * _radians;

    final deltaHeading = (heading - target.heading) * _radians;

    final dot =
        math.sin(a) * math.sin(b) +
        math.cos(a) * math.cos(b) * math.cos(deltaHeading);

    return math.acos(dot.clamp(-1.0, 1.0).toDouble()) * _degrees;
  }
}

class SphereCaptureTarget {
  final String id;
  final double heading;
  final double elevation;
  final SphereOrientation? orientation;
  final String? sourcePlanId;
  final double? rollToleranceDegrees;

  /// Unit direction in the session reference frame.
  SphericalDirection get direction => SphericalDirection.fromHeadingElevation(
    headingDegrees: heading,
    elevationDegrees: elevation,
  );

  const SphereCaptureTarget({
    required this.id,
    required this.heading,
    required this.elevation,
    this.orientation,
    this.sourcePlanId,
    this.rollToleranceDegrees,
  });
}

class SphereTargetMatch {
  final SphereCaptureTarget target;
  final double errorDegrees;
  final double? rollErrorDegrees;

  const SphereTargetMatch({
    required this.target,
    required this.errorDegrees,
    this.rollErrorDegrees,
  });

  bool get isRollAligned {
    final rollError = rollErrorDegrees;
    final tolerance = target.rollToleranceDegrees;
    return rollError == null || tolerance == null || rollError <= tolerance;
  }

  bool get isAligned => errorDegrees <= 5.0 && isRollAligned;
}

class SphereCaptureGuide {
  final List<SphereCaptureTarget> targets;

  final Set<String> _captured = {};

  SphereCaptureGuide._(this.targets);

  factory SphereCaptureGuide.fromTargets(
    Iterable<SphereCaptureTarget> targets,
  ) {
    final list = List<SphereCaptureTarget>.unmodifiable(targets);
    final ids = <String>{};
    for (final target in list) {
      if (!ids.add(target.id)) {
        throw ArgumentError('Os IDs dos alvos devem ser únicos.');
      }
    }
    return SphereCaptureGuide._(list);
  }

  factory SphereCaptureGuide.fromHeading(double initialHeading) {
    final targets = <SphereCaptureTarget>[];

    for (final elevation in [-45.0, 0.0, 45.0]) {
      for (var index = 0; index < 8; index++) {
        targets.add(
          SphereCaptureTarget(
            id: 'ring_${elevation.toInt()}_$index',
            heading: (initialHeading + index * 45) % 360,
            elevation: elevation,
          ),
        );
      }
    }

    targets.addAll([
      const SphereCaptureTarget(id: 'zenith', heading: 0, elevation: 90),
      const SphereCaptureTarget(id: 'nadir', heading: 0, elevation: -90),
    ]);

    return SphereCaptureGuide._(targets);
  }

  /// Experimental portrait plan for a wide lens.
  ///
  /// The plan keeps roll at the device's normal portrait reference and only
  /// rotates the horizontal reference by [initialHeading]. At the poles the
  /// heading is intentionally irrelevant.
  factory SphereCaptureGuide.fromStructured16({
    required double initialHeading,
  }) {
    final targets = <SphereCaptureTarget>[];

    void addRing({
      required String name,
      required double elevation,
      required int count,
      double offset = 0,
    }) {
      for (var index = 0; index < count; index++) {
        targets.add(
          SphereCaptureTarget(
            id: 'structured16_${name}_$index',
            heading: (initialHeading + index * 360 / count + offset) % 360,
            elevation: elevation,
          ),
        );
      }
    }

    addRing(name: 'upper', elevation: 45, count: 4);
    addRing(name: 'horizon', elevation: 0, count: 6);
    addRing(name: 'lower', elevation: -45, count: 4);
    targets.addAll([
      SphereCaptureTarget(
        id: 'structured16_zenith',
        heading: initialHeading,
        elevation: 90,
      ),
      SphereCaptureTarget(
        id: 'structured16_nadir',
        heading: initialHeading,
        elevation: -90,
      ),
    ]);

    return SphereCaptureGuide._(targets);
  }

  /// Fixed 16-shot plan used by the guided capture UI.
  ///
  /// Headings are relative to the heading observed when the session starts.
  /// No roll is encoded in a target: alignment is based on the optical axis.
  factory SphereCaptureGuide.fromGuided16({required double initialHeading}) {
    final targets = <SphereCaptureTarget>[];

    void addRing(String ring, double elevation, List<double> headings) {
      for (var index = 0; index < headings.length; index++) {
        targets.add(
          SphereCaptureTarget(
            id: 'guided16_${ring}_$index',
            heading: (initialHeading + headings[index]) % 360,
            elevation: elevation,
            sourcePlanId: 'guided16',
          ),
        );
      }
    }

    addRing('central', 0, const [0, 45, 90, 135, 180, 225, 270, 315]);
    addRing('upper', 50, const [0, 90, 180, 270]);
    addRing('lower', -50, const [45, 135, 225, 315]);
    return SphereCaptureGuide._(targets);
  }

  factory SphereCaptureGuide.fromCameraFov({
    required double initialHeading,
    required double horizontalFov,
    required double verticalFov,
    double desiredOverlap = 0.45,
  }) {
    if (horizontalFov <= 0 ||
        horizontalFov >= 180 ||
        verticalFov <= 0 ||
        verticalFov >= 180 ||
        desiredOverlap <= 0 ||
        desiredOverlap >= 1) {
      throw ArgumentError('Parâmetros de captura inválidos.');
    }

    final targets = <SphereCaptureTarget>[];

    // Espaçamento horizontal inicial.
    final horizontalStep = horizontalFov * (1 - desiredOverlap);

    // Limitamos o passo vertical para aumentar
    // a sobreposição nas regiões intermediárias.
    final verticalStep = math.min(verticalFov * (1 - desiredOverlap), 30.0);

    final ringCount = (180.0 / verticalStep).ceil();

    final ringSpacing = 180.0 / ringCount;

    for (var ring = 0; ring < ringCount; ring++) {
      // Centro da faixa vertical.
      final elevation = -90.0 + ringSpacing * (ring + 0.5);

      // Circunferências horizontais ficam menores
      // conforme nos aproximamos dos polos.
      final latitudeFactor = math.cos(elevation * math.pi / 180.0);

      final effectiveCircumference = 360.0 * latitudeFactor;

      final targetCount = math.max(
        1,
        (effectiveCircumference / horizontalStep).ceil(),
      );

      final azimuthSpacing = 360.0 / targetCount;

      // Alterna o deslocamento para distribuir
      // melhor os alvos entre faixas vizinhas.
      final offset = ring.isOdd ? 0.5 : 0.0;

      for (var index = 0; index < targetCount; index++) {
        final heading =
            (initialHeading + (index + offset) * azimuthSpacing) % 360.0;

        targets.add(
          SphereCaptureTarget(
            id: 'ring_${ring}_$index',
            heading: heading,
            elevation: elevation,
          ),
        );
      }
    }

    // Capturas explícitas dos polos.
    targets.addAll([
      const SphereCaptureTarget(id: 'zenith', heading: 0, elevation: 90),
      const SphereCaptureTarget(id: 'nadir', heading: 0, elevation: -90),
    ]);

    return SphereCaptureGuide._(targets);
  }

  int get capturedCount => _captured.length;

  int get totalCount => targets.length;

  bool get isComplete => capturedCount == totalCount;

  bool isCaptured(String targetId) {
    return _captured.contains(targetId);
  }

  bool unmarkCaptured(String targetId) {
    return _captured.remove(targetId);
  }

  double get progress {
    if (targets.isEmpty) return 0;

    return _captured.length / targets.length;
  }

  void markCaptured(String targetId) {
    if (targets.any((target) => target.id == targetId)) {
      _captured.add(targetId);
    }
  }

  SphereTargetMatch? nearest(
    SphereCameraDirection direction, {
    SphereOrientation? orientation,
  }) {
    SphereTargetMatch? nearestMatch;

    for (final target in targets) {
      if (_captured.contains(target.id)) continue;

      final error = direction.angularDistanceTo(target);
      final rollError = orientation == null || target.orientation == null
          ? null
          : _rollDifferenceDegrees(target.orientation!, orientation);

      if (nearestMatch == null || error < nearestMatch.errorDegrees) {
        nearestMatch = SphereTargetMatch(
          target: target,
          errorDegrees: error,
          rollErrorDegrees: rollError,
        );
      }
    }

    return nearestMatch;
  }
}

double _rollDifferenceDegrees(
  SphereOrientation expected,
  SphereOrientation actual,
) {
  final expectedNorm = _normalize(expected);
  final actualNorm = _normalize(actual);
  final relative = _multiply(_inverse(expectedNorm), actualNorm);

  // Após a checagem angular, a componente Z do quaternion relativo representa
  // a rotação em torno do eixo óptico local (-Z), isto é, o roll.
  final roll = 2 * math.atan2(relative.z.abs(), relative.w.abs());
  return (roll * _degrees).clamp(0.0, 180.0).toDouble();
}

SphereOrientation _normalize(SphereOrientation value) {
  final norm = math.sqrt(
    value.w * value.w +
        value.x * value.x +
        value.y * value.y +
        value.z * value.z,
  );
  if (norm < 1e-8) throw StateError('Quaternion inválido.');
  return SphereOrientation(
    w: value.w / norm,
    x: value.x / norm,
    y: value.y / norm,
    z: value.z / norm,
    timestampNanos: value.timestampNanos,
  );
}

SphereOrientation _inverse(SphereOrientation value) => SphereOrientation(
  w: value.w,
  x: -value.x,
  y: -value.y,
  z: -value.z,
  timestampNanos: value.timestampNanos,
);

SphereOrientation _multiply(SphereOrientation a, SphereOrientation b) {
  return SphereOrientation(
    w: a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
    x: a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
    y: a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
    z: a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w,
    timestampNanos: b.timestampNanos,
  );
}

class SphereTargetProjection {
  final double x;
  final double y;

  const SphereTargetProjection({required this.x, required this.y});

  static SphereTargetProjection? project({
    required SphereCaptureTarget target,
    required SphereOrientation orientation,
    double horizontalFov = 60,
    double verticalFov = 80,
  }) {
    final heading = target.heading * _radians;
    final elevation = target.elevation * _radians;

    // Direção do alvo no sistema de coordenadas global.
    final dx = math.cos(elevation) * math.sin(heading);
    final dy = math.cos(elevation) * math.cos(heading);
    final dz = math.sin(elevation);

    // Normalização do quaternion.
    final norm = math.sqrt(
      orientation.w * orientation.w +
          orientation.x * orientation.x +
          orientation.y * orientation.y +
          orientation.z * orientation.z,
    );

    if (norm < 1e-8) return null;

    // Quaternion inverso de uma rotação unitária.
    final qw = orientation.w / norm;
    final qx = -orientation.x / norm;
    final qy = -orientation.y / norm;
    final qz = -orientation.z / norm;

    // Rotaciona o vetor global para o referencial do celular.
    final tx = 2 * (qy * dz - qz * dy);
    final ty = 2 * (qz * dx - qx * dz);
    final tz = 2 * (qx * dy - qy * dx);

    final rx = dx + qw * tx + (qy * tz - qz * ty);
    final ry = dy + qw * ty + (qz * tx - qx * tz);
    final rz = dz + qw * tz + (qx * ty - qy * tx);

    // A câmera traseira aponta aproximadamente para -Z.
    // Se o alvo estiver atrás da câmera, não será projetado.
    if (rz >= -0.001) return null;

    final horizontalScale = math.tan(horizontalFov * _radians / 2);

    final verticalScale = math.tan(verticalFov * _radians / 2);

    // Coordenadas normalizadas:
    // centro = (0, 0)
    // esquerda/direita = -1/+1
    // cima/baixo = -1/+1
    return SphereTargetProjection(
      x: (rx / -rz) / horizontalScale,
      y: -(ry / -rz) / verticalScale,
    );
  }
}
