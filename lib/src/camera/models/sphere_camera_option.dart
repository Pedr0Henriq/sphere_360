import '../backends/sphere_camera_backend.dart';

class SphereCameraOption {
  const SphereCameraOption({
    required this.id,
    required this.label,
    required this.backend,
  });

  final String id;
  final String label;
  final SphereCameraBackendKind backend;
}
