import '../repositories/sphere_gallery_repository.dart';

class DeleteSphereSession {
  const DeleteSphereSession(this._repository);
  final SphereGalleryRepository _repository;

  Future<void> call(String sessionId) => _repository.deleteSession(sessionId);
}
