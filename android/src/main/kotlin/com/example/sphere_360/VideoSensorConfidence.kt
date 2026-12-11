package com.example.sphere_360

import com.example.sphere_360.SpherePoseRefiner.Quaternion
import kotlin.math.abs
import kotlin.math.acos

/** Audits rotation-vector discontinuities; never changes raw samples or integrates a trajectory. */
internal object VideoSensorConfidence {
    data class Speed(val time: Long, val degreesPerSecond: Double)

    fun angle(a: Quaternion, b: Quaternion): Double = Math.toDegrees(2 * acos(
        abs(a.w*b.w + a.x*b.x + a.y*b.y + a.z*b.z).coerceIn(0.0, 1.0)))

    fun assess(from: Quaternion, to: Quaternion, start: Long, end: Long, speeds: List<Speed>): Map<String, Any?> {
        val delta = angle(from, to)
        val lo = speeds.binarySearchBy(start) { it.time }.let { if (it >= 0) it else (-it - 2) }
        val hi = speeds.binarySearchBy(end) { it.time }.let { if (it >= 0) it else (-it - 1) }
        var arc = 0.0
        var maxGap = 0L
        var reliable = start < end && lo >= 0 && hi < speeds.size
        if (reliable) {
            for (i in lo until hi) {
                val a = speeds[i]; val b = speeds[i + 1]
                val gap = b.time - a.time
                maxGap = maxOf(maxGap, gap)
                if (gap !in 1..30_000_000 || !a.degreesPerSecond.isFinite() || !b.degreesPerSecond.isFinite()) {
                    reliable = false; break
                }
                val left = maxOf(start, a.time); val right = minOf(end, b.time)
                if (right <= left) continue
                fun speed(t: Long) = a.degreesPerSecond + (b.degreesPerSecond - a.degreesPerSecond) * (t-a.time).toDouble()/gap
                arc += (speed(left) + speed(right)) * .5 * (right-left)/1e9
            }
        }
        return mapOf("orientationDeltaDegrees" to delta,
            "gyroArcLengthDegrees" to arc.takeIf { reliable }, "gyroIntervalReliable" to reliable,
            "gyroMaxSampleGapNanos" to maxGap,
            "orientationDiscontinuitySuspected" to (reliable && delta > arc + 5.0),
            "confidencePolicy" to "local_prior_only_no_pose_replacement_no_acceptance_gate_relaxation")
    }
}
