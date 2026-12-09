import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import '../../orientation/sphere_orientation.dart';
import '../planning/camera_geometry.dart';

/// Uses an inscribed cone so coverage remains valid when the phone rolls.
class VideoRingPlan {
  VideoRingPlan(double horizontalFov, double verticalFov)
    : radius = math.min(horizontalFov, verticalFov) / 2 - 12 {
    if (!radius.isFinite || radius < 5 || radius >= 78) {
      throw ArgumentError('Campo de visão insuficiente ou inválido.');
    }
    final outerPitch = 90 - radius + 1;
    final sideRings = (outerPitch / (1.55 * radius)).ceil();
    pitches = List.unmodifiable([
      0.0,
      for (var i = 1; i <= sideRings; i++) outerPitch * i / sideRings,
      for (var i = 1; i <= sideRings; i++) -outerPitch * i / sideRings,
    ]);
  }

  static const bins = 90;
  static const pitchTolerance = 4.0;
  static const speedLimit = 35.0;
  final double radius;
  late final List<double> pitches;
}

class VideoRingPose {
  const VideoRingPose(this.heading, this.pitch);

  final double heading;
  final double pitch;

  static VideoRingPose? fromOrientation(SphereOrientation q) {
    final norm = q.w * q.w + q.x * q.x + q.y * q.y + q.z * q.z;
    if (!norm.isFinite || norm < 1e-12) return null;
    final x = -2 * (q.x * q.z + q.w * q.y) / norm;
    final y = -2 * (q.y * q.z - q.w * q.x) / norm;
    final z = -1 + 2 * (q.x * q.x + q.y * q.y) / norm;
    return VideoRingPose(
      (math.atan2(x, y) * 180 / math.pi + 360) % 360,
      math.asin(z.clamp(-1, 1)) * 180 / math.pi,
    );
  }
}

class VideoRingCoverage {
  VideoRingCoverage(this.plan)
    : bins = List.generate(
        plan.pitches.length,
        (_) => List.filled(VideoRingPlan.bins, false),
      );

  final VideoRingPlan plan;
  final List<List<bool>> bins;
  int currentRing = 0;
  double pitch = 0;
  double heading = 0;
  double speed = 0;
  bool _hasHeading = false;
  int direction = 0;

  bool get complete => currentRing == bins.length;
  double get targetPitch =>
      plan.pitches[math.min(currentRing, bins.length - 1)];
  bool get onPitch =>
      (pitch - targetPitch).abs() <= VideoRingPlan.pitchTolerance;
  double get ringProgress => complete
      ? 1
      : bins[currentRing].where((bin) => bin).length / VideoRingPlan.bins;

  void updateOrientation(SphereOrientation q) {
    final pose = VideoRingPose.fromOrientation(q);
    if (pose == null) return;
    pitch = pose.pitch;
    final nextHeading = pose.heading;
    final delta = (nextHeading - heading + 540) % 360 - 180;
    if (_hasHeading && delta.abs() > 0.25) direction = delta.sign.toInt();
    _hasHeading = true;
    heading = nextHeading;
    speed = q.angularVelocityDegreesPerSecond ?? double.nan;
  }

  bool addFrame({
    required double heading,
    required double pitch,
    required double speed,
  }) {
    if (complete ||
        !heading.isFinite ||
        !pitch.isFinite ||
        !speed.isFinite ||
        (pitch - targetPitch).abs() > VideoRingPlan.pitchTolerance ||
        speed > VideoRingPlan.speedLimit) {
      return false;
    }
    final azimuth = (heading % 360 + 360) % 360;
    final index = (azimuth / (360 / VideoRingPlan.bins)).floor();
    if (bins[currentRing][index]) return false;
    bins[currentRing][index] = true;
    if (bins[currentRing].every((bin) => bin)) currentRing++;
    return true;
  }

  /// World-space coverage mask at equirectangular pixel centers.
  List<bool> coverageMask(int width, int height) {
    final centers = [
      for (var ring = 0; ring < bins.length; ring++)
        for (var bin = 0; bin < bins[ring].length; bin++)
          if (bins[ring][bin])
            SphericalDirection.fromHeadingElevation(
              headingDegrees: (bin + 0.5) * 360 / VideoRingPlan.bins,
              elevationDegrees: plan.pitches[ring],
            ),
    ];
    final limit = math.cos(plan.radius * math.pi / 180) - 1e-12;
    return [
      for (var y = 0; y < height; y++)
        for (var x = 0; x < width; x++)
          _covers(
            SphericalDirection.fromHeadingElevation(
              headingDegrees: (x + 0.5) * 360 / width,
              elevationDegrees: 90 - (y + 0.5) * 180 / height,
            ),
            centers,
            limit,
          ),
    ];
  }

  bool _covers(
    SphericalDirection point,
    List<SphericalDirection> centers,
    double limit,
  ) => centers.any(
    (c) => point.x * c.x + point.y * c.y + point.z * c.z >= limit,
  );
}

(Uint8List, double) buildVideoCoverageMask(VideoRingCoverage coverage) {
  const width = 360;
  const height = 180;
  final mask = coverage.coverageMask(width, height);
  final scanlines = Uint8List((width + 1) * height);
  var weightedCovered = 0.0;
  var total = 0.0;
  for (var y = 0; y < height; y++) {
    final weight = math.sin((y + 0.5) * math.pi / height);
    for (var x = 0; x < width; x++) {
      total += weight;
      if (!mask[y * width + x]) continue;
      weightedCovered += weight;
      scanlines[y * (width + 1) + x + 1] = 255;
    }
  }
  final header = ByteData(13)
    ..setUint32(0, width)
    ..setUint32(4, height)
    ..setUint8(8, 8);
  final png = BytesBuilder()
    ..add([137, 80, 78, 71, 13, 10, 26, 10])
    ..add(_pngChunk('IHDR', header.buffer.asUint8List()))
    ..add(_pngChunk('IDAT', ZLibEncoder().convert(scanlines)))
    ..add(_pngChunk('IEND', const []));
  return (png.takeBytes(), 100 * weightedCovered / total);
}

Uint8List _pngChunk(String name, List<int> data) {
  final payload = [...name.codeUnits, ...data];
  var crc = 0xffffffff;
  for (final byte in payload) {
    crc ^= byte;
    for (var bit = 0; bit < 8; bit++) {
      crc = (crc >>> 1) ^ ((crc & 1) == 0 ? 0 : 0xedb88320);
    }
  }
  final length = ByteData(4)..setUint32(0, data.length);
  final checksum = ByteData(4)..setUint32(0, crc ^ 0xffffffff);
  return Uint8List.fromList([
    ...length.buffer.asUint8List(),
    ...payload,
    ...checksum.buffer.asUint8List(),
  ]);
}
