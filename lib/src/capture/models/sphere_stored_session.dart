class SphereStoredSession {
  const SphereStoredSession({
    required this.id,
    required this.framePaths,
    required this.modifiedAt,
    this.createdAt,
    this.panoramaPath,
    this.enhancedPanoramaPath,
    this.capturePlanId,
  });

  final String id;
  final List<String> framePaths;
  final DateTime modifiedAt;
  final DateTime? createdAt;
  final String? panoramaPath;
  final String? enhancedPanoramaPath;
  final String? capturePlanId;

  int get frameCount => framePaths.length;

  /// Indica se a captura foi feita no modo rápido horizontal/parcial.
  bool get isHorizontalPanorama =>
      capturePlanId?.startsWith('horizontal_') ?? false;
}
