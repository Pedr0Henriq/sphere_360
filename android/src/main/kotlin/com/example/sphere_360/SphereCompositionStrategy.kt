package com.example.sphere_360

internal enum class SphereCompositionStrategy {
    BLEND_LEGACY,
    MAX,
    MAX_FEATHER;

    data class Resolution(
        val requested: String,
        val executed: SphereCompositionStrategy,
        val fallbackUsed: Boolean,
        val fallbackReason: String?,
    )

    companion object {
        fun resolve(value: String?): Resolution {
            val requested = value?.trim()?.uppercase().takeUnless { it.isNullOrEmpty() }
                ?: MAX_FEATHER.name
            return when (requested) {
                BLEND_LEGACY.name -> Resolution(requested, BLEND_LEGACY, false, null)
                MAX.name -> Resolution(requested, MAX, false, null)
                MAX_FEATHER.name -> Resolution(requested, MAX_FEATHER, false, null)
                "SEAM_FEATHER", "SEAM_REFINED_FEATHER" -> Resolution(
                    requested,
                    MAX_FEATHER,
                    true,
                    "native_seam_optimizer_not_implemented;using_max_feather",
                )
                else -> Resolution(
                    requested,
                    MAX_FEATHER,
                    true,
                    "unknown_native_composition;using_max_feather",
                )
            }
        }
    }
}
