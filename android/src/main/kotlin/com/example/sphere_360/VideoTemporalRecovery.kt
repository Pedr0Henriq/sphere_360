package com.example.sphere_360

/** Bounded decoder windows in container microseconds, preserving every endpoint. */
internal object VideoTemporalRecovery {
    fun windows(pts: Set<Long>, maximumGapUs: Long = 2_000_000): List<LongRange> {
        require(maximumGapUs >= 0)
        val sorted = pts.sorted()
        if (sorted.isEmpty()) return emptyList()
        val result = ArrayList<LongRange>()
        var start = sorted.first()
        var end = start
        for (point in sorted.drop(1)) {
            if (point - end > maximumGapUs) {
                result += start..end
                start = point
            }
            end = point
        }
        result += start..end
        return result
    }
}
