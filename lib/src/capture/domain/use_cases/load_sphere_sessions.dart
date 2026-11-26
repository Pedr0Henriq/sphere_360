import '../../models/sphere_stored_session.dart';
import '../repositories/sphere_gallery_repository.dart';

class LoadSphereSessions {
  const LoadSphereSessions(this._repository);
  final SphereGalleryRepository _repository;

  Future<List<SphereStoredSession>> call() => _repository.listSessions();
}
