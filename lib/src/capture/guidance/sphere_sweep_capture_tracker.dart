import '../../orientation/sphere_orientation.dart';
import 'sphere_capture_guide.dart';
import 'sphere_guided_capture_tracker.dart';

enum SphereSweepFeedback {
  ready,
  sweeping,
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

/// Controla a captura contínua sobre o eixo horizontal ("modo vídeo"):
/// dispara capturas automaticamente conforme o aparelho gira sobre ângulos
/// ainda não cobertos, sem exigir parada em alvos fixos.
class SphereSweepCaptureTracker {
  static const int _bucketCount = 72; // 5° por segmento
  static const double _bucketDegrees = 360.0 / _bucketCount;
  static const double maxAngularSpeedDegPerSec = 45.0;
  static const double maxElevationDeviationDeg = 25.0;
  static const int _minCaptureGapNanos = 180000000; // 180 ms

  final double horizontalFovDegrees;
  final double stepDegrees;
  final List<double> _capturedHeadings = [];
  final List<bool> _buckets = List<bool>.filled(_bucketCount, false);

  SphereOrientation? _previousSample;
  int _lastTriggerNanos = 0;

  SphereSweepCaptureTracker({required this.horizontalFovDegrees})
    : stepDegrees = (horizontalFovDegrees * 0.72).clamp(22.0, 55.0);

  List<bool> get coverageBuckets => List<bool>.unmodifiable(_buckets);

  int get capturedCount => _capturedHeadings.length;

  double get coverageFraction {
    var filled = 0;
    for (final covered in _buckets) {
      if (covered) filled++;
    }
    return filled / _bucketCount;
  }

  double get coveredDegrees => coverageFraction * 360.0;

  bool get isComplete => coverageFraction >= 0.97;

  void reset() {
    _capturedHeadings.clear();
    _buckets.fillRange(0, _bucketCount, false);
    _previousSample = null;
    _lastTriggerNanos = 0;
  }

  void markCaptured(double headingDegrees) {
    final normalized = _normalizeHeading(headingDegrees);
    _capturedHeadings.add(normalized);
    final halfFov = horizontalFovDegrees / 2.0;
    for (var i = 0; i < _bucketCount; i++) {
      final bucketCenter = (i + 0.5) * _bucketDegrees;
      if (_circularDistance(normalized, bucketCenter) <= halfFov) {
        _buckets[i] = true;
      }
    }
  }

  void removeLastCaptured() {
    if (_capturedHeadings.isEmpty) return;
    _capturedHeadings.removeLast();
    _buckets.fillRange(0, _bucketCount, false);
    final halfFov = horizontalFovDegrees / 2.0;
    for (final heading in _capturedHeadings) {
      for (var i = 0; i < _bucketCount; i++) {
        final bucketCenter = (i + 0.5) * _bucketDegrees;
        if (_circularDistance(heading, bucketCenter) <= halfFov) {
          _buckets[i] = true;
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
    final needsFrame = _capturedHeadings.isEmpty ||
        _distanceToNearestCaptured(heading) >= stepDegrees;

    final shouldCapture = !isBusy && cooledDown && needsFrame;
    if (shouldCapture) {
      _lastTriggerNanos = now;
    }

    return SphereSweepEvaluation(
      feedback: _capturedHeadings.isEmpty
          ? SphereSweepFeedback.ready
          : SphereSweepFeedback.sweeping,
      shouldCapture: shouldCapture,
      coverageFraction: coverageFraction,
      coveredDegrees: coveredDegrees,
      currentElevation: elevation,
    );
  }

  double _distanceToNearestCaptured(double heading) {
    var nearest = 360.0;
    for (final existing in _capturedHeadings) {
      final d = _circularDistance(heading, existing);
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
