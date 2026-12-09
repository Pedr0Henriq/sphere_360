package com.example.sphere_360

/** Global validation is deliberately stricter than detecting a loop. */
internal object VideoRefinementValidation {
    fun rejectionReasons(
        edges: Int, loops: Int, components: Int, before: Double?, after: Double?,
        componentResidualsAccepted: Boolean, corrections: List<Double>,
    ): List<String> = buildList {
        if (edges == 0) add("no_visual_correspondences")
        if (loops == 0) add("no_loop_closure")
        if (components != 1) add("disconnected_graph")
        if (edges > 0 && (before == null || after == null || !before.isFinite() ||
                !after.isFinite() || after > before || !componentResidualsAccepted)) add("residual_increased")
        if (corrections.any { !it.isFinite() || it >= 8.0 }) add("excessive_angular_corrections")
    }
}
