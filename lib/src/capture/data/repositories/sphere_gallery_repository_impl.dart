import '../../domain/repositories/sphere_gallery_repository.dart';
import '../../models/sphere_ai_enhancement_result.dart';
import '../../models/sphere_panorama_result.dart';
import '../../models/sphere_stored_session.dart';
import '../../services/sphere_ai_enhancement_service.dart';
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
  Future<SphereAiEnhancementResult> enhancePanorama({
    required String sessionId,
    required Uri backendUri,
    bool replaceExisting = false,
  }) async {
    final directory = await _sessionStore.sessionDirectoryPath(sessionId);
    final sessions = await _sessionStore.listSessions();
    final session = sessions.where((item) => item.id == sessionId).firstOrNull;
    final originalPath = session?.panoramaPath;
    if (originalPath == null) {
      throw StateError('Esta sessão ainda não possui panorama original.');
    }
    return SphereAiEnhancementService(backendUri: backendUri).enhance(
      sessionDirectory: directory,
      originalPath: originalPath,
      replaceExisting: replaceExisting,
    );
  }

  @override
  Future<void> discardEnhancement(String sessionId) =>
      _sessionStore.deleteAiEnhancement(sessionId);

  @override
  Future<void> deleteSession(String sessionId) =>
      _sessionStore.deleteSession(sessionId);
}
