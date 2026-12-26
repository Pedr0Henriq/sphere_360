import '../../domain/repositories/sphere_gallery_repository.dart';
import '../../models/sphere_panorama_result.dart';
import '../../models/sphere_stored_session.dart';
import '../../services/sphere_panorama_service.dart';
import '../../services/sphere_session_store.dart';

class SphereGalleryRepositoryImpl implements SphereGalleryRepository {
  SphereGalleryRepositoryImpl({
    required SphereSessionStore sessionStore,
    required SpherePanoramaService panoramaService,
  }) : this._(sessionStore, panoramaService);

  SphereGalleryRepositoryImpl._(this._sessionStore, this._panoramaService);

  final SphereSessionStore _sessionStore;
  final SpherePanoramaService _panoramaService;

  @override
  Future<List<SphereStoredSession>> listSessions() =>
      _sessionStore.listSessions();

  @override
  Future<SpherePanoramaResult> generatePanorama(String sessionId) async {
    final directory = await _sessionStore.sessionDirectoryPath(sessionId);
    await _sessionStore.deleteGeneratedPanoramas(sessionId);
    return _panoramaService.generate(sessionDirectory: directory);
  }

  @override
  Future<void> deleteSession(String sessionId) =>
      _sessionStore.deleteSession(sessionId);
}
