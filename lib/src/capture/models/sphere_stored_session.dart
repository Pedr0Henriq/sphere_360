class SphereStoredSession {
  const SphereStoredSession({
    required this.id,
    required this.framePaths,
    required this.modifiedAt,
    this.createdAt,
    this.panoramaPath,
    this.enhancedPanoramaPath,
    this.capturePlanId,
    this.videoPath,
    this.videoFrameCount,
    this.videoCoverageComplete,
  });

  final String id;
  final List<String> framePaths;
  final DateTime modifiedAt;
  final DateTime? createdAt;
  final String? panoramaPath;
  final String? enhancedPanoramaPath;
  final String? capturePlanId;

  final String? videoPath;
  final int? videoFrameCount;
  final bool? videoCoverageComplete;

  int get frameCount => framePaths.length;
}
