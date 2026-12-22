import 'dart:math' as math;

import '../../orientation/sphere_orientation.dart';
import '../planning/camera_geometry.dart';
import '../planning/sphere_capture_plan_runner.dart';
import 'sphere_capture_guide.dart';
import 'sphere_guided_capture_tracker.dart';

enum SphereSweepFeedback {
  ready,
  sweeping,
  sweepUpper,
  sweepLower,
  tooFast,
  tiltUp,
  tiltDown,
  complete,
}

class SphereSweepEvaluation {
  final SphereSweepFeedback feedback;
  final bool shouldCapture;
  final double coverageFraction;
  final double coveredDegrees;
  final double currentElevation;

  const SphereSweepEvaluation({
    required this.feedback,
    required this.shouldCapture,
    required this.coverageFraction,
    required this.coveredDegrees,
    required this.currentElevation,
  });
}

class _Vec3 {
  final double x;
  final double y;
  final double z;

  const _Vec3(this.x, this.y, this.z);

  factory _Vec3.fromHeadingElevation(double headingDeg, double elevationDeg) {
    final h = headingDeg * math.pi / 180.0;
    final e = elevationDeg * math.pi / 180.0;
    final cosE = math.cos(e);
    return _Vec3(cosE * math.sin(h), cosE * math.cos(h), math.sin(e));
  }

  double angleDegreesTo(_Vec3 other) {
    final dot = (x * other.x + y * other.y + z * other.z).clamp(-1.0, 1.0);
    return math.acos(dot) * 180.0 / math.pi;
  }
}

/// Controla a captura contínua ("modo vídeo") tanto no eixo horizontal quanto
/// na esfera 360° completa usando projeção retangular real do FOV da câmera:
/// - Velocidade angular controlada (<= 18°/s) para evitar motion blur e atraso
///   de quaternion no CameraX.
/// - Cobertura real de 100% na grade esférica (sem superestimar o FOV).
/// - Preenche automaticamente qualquer buraco remanescente ao apontar para ele.
class SphereSweepCaptureTracker {
  static const int horizontalBucketCount = 72; // 5° por segmento
  static const int sphereGridCols = 36; // 10° azimute
  static const int sphereGridRows = 18; // 10° elevação
  static const double maxAngularSpeedDegPerSec = 18.0;
  static const double maxElevationDeviationDeg = 22.0;
  static const int _minCaptureGapNanos = 220000000; // 220 ms

  final SphereCaptureMode mode;
  final double horizontalFovDegrees;
  final double verticalFovDegrees;
  final double stepDegrees;
  final CameraGeometry _geometry;

  final List<_Vec3> _capturedDirections = [];
  final List<double> _capturedHeadings = [];
  final List<bool> _horizontalBuckets = List<bool>.filled(
    horizontalBucketCount,
    false,
  );
  final List<bool> _sphereGrid = List<bool>.filled(
    sphereGridCols * sphereGridRows,
    false,
  );
  late final List<SphericalDirection> _gridVectors;

  SphereOrientation? _previousSample;
  int _lastTriggerNanos = 0;

  SphereSweepCaptureTracker({
    required this.horizontalFovDegrees,
    this.verticalFovDegrees = 70.0,
    this.mode = SphereCaptureMode.horizontal,
  }) : stepDegrees = mode == SphereCaptureMode.horizontal
           ? (horizontalFovDegrees * 0.62).clamp(18.0, 46.0)
           : (math.min(horizontalFovDegrees, verticalFovDegrees) * 0.58)
                 .clamp(18.0, 42.0),
       // Margem conservadora de 92% do FOV para garantir sobreposição real
       // sem buracos mesmo com pequenas variações de paralaxe/latência.
       _geometry = CameraGeometry(
         horizontalFovDegrees: (horizontalFovDegrees * 0.92).clamp(10.0, 175.0),
         verticalFovDegrees: (verticalFovDegrees * 0.92).clamp(10.0, 175.0),
       ) {
    _gridVectors = List<SphericalDirection>.generate(
      sphereGridCols * sphereGridRows,
      (idx) {
        final row = idx ~/ sphereGridCols;
        final col = idx % sphereGridCols;
        final el = 90.0 - (row + 0.5) * (180.0 / sphereGridRows);
        final az = (col + 0.5) * (360.0 / sphereGridCols);
        return SphericalDirection.fromHeadingElevation(
          headingDegrees: az,
          elevationDegrees: el,
        );
      },
      growable: false,
    );
  }

  bool get isFullSphere => mode == SphereCaptureMode.fullSphere;

  List<bool> get coverageBuckets => List<bool>.unmodifiable(_horizontalBuckets);

  List<bool> get sphereCoverageGrid => List<bool>.unmodifiable(_sphereGrid);

  int get capturedCount => _capturedDirections.length;

  double get coverageFraction {
    if (!isFullSphere) {
      var filled = 0;
      for (final covered in _horizontalBuckets) {
        if (covered) filled++;
      }
      return filled / horizontalBucketCount;
    }
    var filled = 0;
    for (final covered in _sphereGrid) {
      if (covered) filled++;
    }
    return filled / _sphereGrid.length;
  }

  double get coveredDegrees => coverageFraction * 360.0;

  /// Exige 100% das células reais cobertas antes de encerrar automaticamente.
  bool get isComplete => !isFullSphere
      ? _horizontalBuckets.every((covered) => covered)
      : _sphereGrid.every((covered) => covered);

  void reset() {
    _capturedDirections.clear();
    _capturedHeadings.clear();
    _horizontalBuckets.fillRange(0, horizontalBucketCount, false);
    _sphereGrid.fillRange(0, _sphereGrid.length, false);
    _previousSample = null;
    _lastTriggerNanos = 0;
  }

  /// Marca a região realmente coberta pelo frame capturado usando o quaternion
  /// real (projeção retangular exata do FOV), evitando falsos positivos.
  void markCapturedOrientation(SphereOrientation orientation) {
    final dir = SphereCameraDirection.fromOrientation(orientation);
    final normalized = _normalizeHeading(dir.heading);
    _capturedHeadings.add(normalized);
    _capturedDirections.add(
      _Vec3.fromHeadingElevation(normalized, dir.elevation),
    );

    if (!isFullSphere) {
      final halfFov = (horizontalFovDegrees * 0.92) / 2.0;
      const bucketDeg = 360.0 / horizontalBucketCount;
      for (var i = 0; i < horizontalBucketCount; i++) {
        final center = (i + 0.5) * bucketDeg;
        if (_circularDistance(normalized, center) <= halfFov) {
          _horizontalBuckets[i] = true;
        }
      }
      return;
    }

    for (var i = 0; i < _gridVectors.length; i++) {
      if (_sphereGrid[i]) continue;
      if (_geometry.containsGlobalDirection(_gridVectors[i], orientation)) {
        _sphereGrid[i] = true;
      }
    }
  }

  /// Atalho para testes ou cenários sem roll.
  void markCaptured(double headingDegrees, {double elevationDegrees = 0}) {
    final normalized = _normalizeHeading(headingDegrees);
    final vec = _Vec3.fromHeadingElevation(normalized, elevationDegrees);
    _capturedHeadings.add(normalized);
    _capturedDirections.add(vec);

    if (!isFullSphere) {
      final halfFov = (horizontalFovDegrees * 0.92) / 2.0;
      const bucketDeg = 360.0 / horizontalBucketCount;
      for (var i = 0; i < horizontalBucketCount; i++) {
        final center = (i + 0.5) * bucketDeg;
        if (_circularDistance(normalized, center) <= halfFov) {
          _horizontalBuckets[i] = true;
        }
      }
      return;
    }

    final halfH = (horizontalFovDegrees * 0.92) / 2.0;
    final halfV = (verticalFovDegrees * 0.92) / 2.0;
    for (var row = 0; row < sphereGridRows; row++) {
      final el = 90.0 - (row + 0.5) * (180.0 / sphereGridRows);
      if ((el - elevationDegrees).abs() > halfV) continue;
      final cosEl = math.cos(el * math.pi / 180.0).abs().clamp(0.15, 1.0);
      final azTolerance = halfH / cosEl;
      for (var col = 0; col < sphereGridCols; col++) {
        final idx = row * sphereGridCols + col;
        if (_sphereGrid[idx]) continue;
        final az = (col + 0.5) * (360.0 / sphereGridCols);
        if (_circularDistance(normalized, az) <= azTolerance) {
          _sphereGrid[idx] = true;
        }
      }
    }
  }

  SphereSweepEvaluation evaluate({
    required SphereOrientation orientation,
    required bool isBusy,
  }) {
    final previous = _previousSample;
    _previousSample = orientation;

    final direction = SphereCameraDirection.fromOrientation(orientation);
    final heading = _normalizeHeading(direction.heading);
    final elevation = direction.elevation;

    if (isComplete) {
      return SphereSweepEvaluation(
        feedback: SphereSweepFeedback.complete,
        shouldCapture: false,
        coverageFraction: coverageFraction,
        coveredDegrees: coveredDegrees,
        currentElevation: elevation,
      );
    }

    if (!isFullSphere) {
      if (elevation > maxElevationDeviationDeg) {
        return SphereSweepEvaluation(
          feedback: SphereSweepFeedback.tiltDown,
          shouldCapture: false,
          coverageFraction: coverageFraction,
          coveredDegrees: coveredDegrees,
          currentElevation: elevation,
        );
      }
      if (elevation < -maxElevationDeviationDeg) {
        return SphereSweepEvaluation(
          feedback: SphereSweepFeedback.tiltUp,
          shouldCapture: false,
          coverageFraction: coverageFraction,
          coveredDegrees: coveredDegrees,
          currentElevation: elevation,
        );
      }
    }

    final angularSpeed =
        orientation.angularVelocityDegreesPerSecond ??
        SphereGuidedCaptureTracker.calculateAngularSpeed(previous, orientation);
    if (angularSpeed != null && angularSpeed > maxAngularSpeedDegPerSec) {
      return SphereSweepEvaluation(
        feedback: SphereSweepFeedback.tooFast,
        shouldCapture: false,
        coverageFraction: coverageFraction,
        coveredDegrees: coveredDegrees,
        currentElevation: elevation,
      );
    }

    final now = orientation.timestampNanos;
    final cooledDown =
        _lastTriggerNanos == 0 ||
        (now - _lastTriggerNanos) >= _minCaptureGapNanos;

    final bool needsFrame;
    if (_capturedDirections.isEmpty) {
      needsFrame = true;
    } else if (!isFullSphere) {
      final dist = _distanceToNearestHeading(heading);
      final centerBucket =
          (heading / (360.0 / horizontalBucketCount)).floor() %
          horizontalBucketCount;
      needsFrame =
          dist >= stepDegrees ||
          (!_horizontalBuckets[centerBucket] && dist >= stepDegrees * 0.45);
    } else {
      final currentVec = _Vec3.fromHeadingElevation(heading, elevation);
      final dist = _distanceToNearestDirection(currentVec);
      final centerUncovered = !_isCenterCellCovered(heading, elevation);
      needsFrame =
          dist >= stepDegrees || (centerUncovered && dist >= stepDegrees * 0.45);
    }

    final shouldCapture = !isBusy && cooledDown && needsFrame;
    if (shouldCapture) {
      _lastTriggerNanos = now;
    }

    return SphereSweepEvaluation(
      feedback: _nextFeedback(),
      shouldCapture: shouldCapture,
      coverageFraction: coverageFraction,
      coveredDegrees: coveredDegrees,
      currentElevation: elevation,
    );
  }

  bool _isCenterCellCovered(double heading, double elevation) {
    final row = (((90.0 - elevation.clamp(-90.0, 90.0)) / 180.0) * sphereGridRows)
        .floor()
        .clamp(0, sphereGridRows - 1);
    final col = ((heading / 360.0) * sphereGridCols).floor() % sphereGridCols;
    return _sphereGrid[row * sphereGridCols + col];
  }

  SphereSweepFeedback _nextFeedback() {
    if (_capturedDirections.isEmpty) return SphereSweepFeedback.ready;
    if (!isFullSphere) return SphereSweepFeedback.sweeping;
    if (_bandCoverage(6, 12) < 0.95) return SphereSweepFeedback.sweeping;
    if (_bandCoverage(0, 6) < 0.95) return SphereSweepFeedback.sweepUpper;
    if (_bandCoverage(12, 18) < 0.95) return SphereSweepFeedback.sweepLower;
    return SphereSweepFeedback.sweeping;
  }

  double _bandCoverage(int startRow, int endRow) {
    var total = 0;
    var filled = 0;
    for (var row = startRow; row < endRow; row++) {
      for (var col = 0; col < sphereGridCols; col++) {
        total++;
        if (_sphereGrid[row * sphereGridCols + col]) filled++;
      }
    }
    return total == 0 ? 0 : filled / total;
  }

  double _distanceToNearestHeading(double heading) {
    var nearest = 360.0;
    for (final existing in _capturedHeadings) {
      final d = _circularDistance(heading, existing);
      if (d < nearest) nearest = d;
    }
    return nearest;
  }

  double _distanceToNearestDirection(_Vec3 current) {
    var nearest = 180.0;
    for (final existing in _capturedDirections) {
      final d = current.angleDegreesTo(existing);
      if (d < nearest) nearest = d;
    }
    return nearest;
  }

  static double _normalizeHeading(double degrees) =>
      ((degrees % 360.0) + 360.0) % 360.0;

  static double _circularDistance(double a, double b) {
    final diff = (a - b).abs() % 360.0;
    return diff > 180.0 ? 360.0 - diff : diff;
  }
}
