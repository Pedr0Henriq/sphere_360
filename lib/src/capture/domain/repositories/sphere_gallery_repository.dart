import '../../models/sphere_ai_enhancement_result.dart';
import '../../models/sphere_panorama_result.dart';
import '../../models/sphere_stored_session.dart';

abstract interface class SphereGalleryRepository {
  Future<List<SphereStoredSession>> listSessions();
  Future<SpherePanoramaResult> generatePanorama(String sessionId);
  Future<SphereAiEnhancementResult> enhancePanorama({
    required String sessionId,
    required Uri backendUri,
    bool replaceExisting = false,
  });
  Future<void> discardEnhancement(String sessionId);
  Future<void> deleteSession(String sessionId);
}
