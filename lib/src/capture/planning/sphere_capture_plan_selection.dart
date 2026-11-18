enum SphereCapturePlanSelection { structured16, compact13, fov }

class SphereCapturePlanSelector {
  const SphereCapturePlanSelector._();

  static SphereCapturePlanSelection resolve({
    required String requestedPlan,
    required bool legacyStructured16,
    required bool ultrawideCompatible,
    required bool debugMode,
  }) {
    if (!debugMode || !ultrawideCompatible) {
      return SphereCapturePlanSelection.fov;
    }
    final requested = requestedPlan.trim().toLowerCase();
    if (requested.isNotEmpty) {
      if (requested == 'compact13') {
        return SphereCapturePlanSelection.compact13;
      }
      if (requested == 'structured16') {
        return SphereCapturePlanSelection.structured16;
      }
      return SphereCapturePlanSelection.fov;
    }
    // Sem define explícito, structured16 é o plano padrão da ultrawide.
    return SphereCapturePlanSelection.structured16;
  }
}
