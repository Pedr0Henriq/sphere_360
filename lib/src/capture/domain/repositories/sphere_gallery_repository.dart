import '../../models/sphere_panorama_result.dart';
import '../../models/sphere_stored_session.dart';

abstract interface class SphereGalleryRepository {
  Future<List<SphereStoredSession>> listSessions();
  Future<SpherePanoramaResult> generatePanorama(String sessionId);
  Future<void> deleteSession(String sessionId);
}
