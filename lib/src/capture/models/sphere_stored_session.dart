class SphereStoredSession {
  const SphereStoredSession({
    required this.id,
    required this.framePaths,
    required this.modifiedAt,
  });

  final String id;
  final List<String> framePaths;
  final DateTime modifiedAt;

  int get frameCount => framePaths.length;
}
