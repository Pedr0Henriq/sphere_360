import '../../models/sphere_panorama_result.dart';
import '../repositories/sphere_gallery_repository.dart';

class GenerateSpherePanorama {
  const GenerateSpherePanorama(this._repository);
  final SphereGalleryRepository _repository;

  Future<SpherePanoramaResult> call(String sessionId) =>
      _repository.generatePanorama(sessionId);
}
