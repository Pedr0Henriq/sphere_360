class SphereStoredSession {
  const SphereStoredSession({
    required this.id,
    required this.framePaths,
    required this.modifiedAt,
    this.createdAt,
  });

  final String id;
  final List<String> framePaths;
  final DateTime modifiedAt;
  final DateTime? createdAt;

  int get frameCount => framePaths.length;
}
