import '../repositories/sphere_gallery_repository.dart';

class DiscardSphereEnhancement {
  const DiscardSphereEnhancement(this._repository);
  final SphereGalleryRepository _repository;

  Future<void> call(String sessionId) =>
      _repository.discardEnhancement(sessionId);
}
