class SphereOrientation {
  final double w;
  final double x;
  final double y;
  final double z;

  final int timestampNanos;
  final double? angularVelocityDegreesPerSecond;

  const SphereOrientation({
    required this.w,
    required this.x,
    required this.y,
    required this.z,
    required this.timestampNanos,
    this.angularVelocityDegreesPerSecond,
  });

  factory SphereOrientation.fromEvent(Object? event) {
    final map = event as Map;

    return SphereOrientation(
      w: (map['w'] as num).toDouble(),
      x: (map['x'] as num).toDouble(),
      y: (map['y'] as num).toDouble(),
      z: (map['z'] as num).toDouble(),
      timestampNanos: (map['timestampNanos'] as num).toInt(),
      angularVelocityDegreesPerSecond:
          (map['angularVelocityDegreesPerSecond'] as num?)?.toDouble(),
    );
  }
}
