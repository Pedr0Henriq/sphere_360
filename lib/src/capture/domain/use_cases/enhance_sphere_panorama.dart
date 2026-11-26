import '../../models/sphere_ai_enhancement_result.dart';
import '../repositories/sphere_gallery_repository.dart';

class EnhanceSpherePanorama {
  const EnhanceSpherePanorama(this._repository);
  final SphereGalleryRepository _repository;

  Future<SphereAiEnhancementResult> call({
    required String sessionId,
    required Uri backendUri,
    bool replaceExisting = false,
  }) => _repository.enhancePanorama(
    sessionId: sessionId,
    backendUri: backendUri,
    replaceExisting: replaceExisting,
  );
}
