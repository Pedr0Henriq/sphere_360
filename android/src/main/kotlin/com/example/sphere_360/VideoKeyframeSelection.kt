package com.example.sphere_360

import com.example.sphere_360.SpherePoseRefiner.Quaternion
import com.example.sphere_360.SpherePoseRefiner.Vec
import java.util.BitSet
import kotlin.math.abs
import kotlin.math.acos
import kotlin.math.ln
import kotlin.math.sqrt

internal data class VideoFrameCandidate(
    val ptsUs: Long,
    val orientation: Quaternion?,
    val laplacianVariance: Double,
    val exposureClipping: Double,
    val cornerFraction: Double,
    val rotationDuringExposureDegrees: Double?,
) {
    val quality = ln(1 + laplacianVariance) + 2 * sqrt(cornerFraction) -
        3 * exposureClipping - (rotationDuringExposureDegrees ?: 0.0).coerceAtMost(4.0)
}

internal class VideoKeyframeSelection(private val radiusDegrees: Double?) {
    private val tracking = ArrayList<VideoFrameCandidate>()
    private var best: VideoFrameCandidate? = null
    private var windowStartUs = -1L
    private var previousOrientation: Quaternion? = null

    fun add(frame: VideoFrameCandidate) {
        if (windowStartUs == -1L) windowStartUs = frame.ptsUs
        val previous = previousOrientation
        val pose = frame.orientation
        val angle = if (previous != null && pose != null) distance(previous, pose) else 0.0
        if (angle >= 5.0 || frame.ptsUs - windowStartUs >= 500_000) {
            flush()
            windowStartUs = frame.ptsUs
        }
        val current = best
        if (current == null ||
            (current.orientation == null && pose != null) ||
            (current.orientation?.let { pose != null } != false && frame.quality > current.quality)
        ) best = frame
    }

    private fun flush() {
        val frame = best ?: return
        tracking += frame
        previousOrientation = frame.orientation
        best = null
    }

    data class Result(val tracking: List<VideoFrameCandidate>, val composition: List<VideoFrameCandidate>,
                      val sampledCoveragePercent: Double?)

    fun finish(): Result {
        flush()
        val radius = radiusDegrees ?: return Result(tracking, emptyList(), null)
        val samples = sphericalSamples()
        val mask = BitSet(samples.size)
        val minimumDot = kotlin.math.cos(Math.toRadians(radius))
        val footprints = tracking.mapNotNull { frame ->
            val pose = frame.orientation ?: return@mapNotNull null
            val forward = pose.rotate(Vec(0.0, 0.0, -1.0))
            val footprint = BitSet(samples.size)
            samples.forEachIndexed { index, ray -> if (ray.dot(forward) >= minimumDot) footprint.set(index) }
            frame to footprint
        }.toMutableList()
        val composition = ArrayList<VideoFrameCandidate>()
        val remaining = BitSet(samples.size)
        while (footprints.isNotEmpty() && mask.cardinality() < samples.size && composition.size < 96) {
            val strongest = footprints.indices.maxByOrNull { index ->
                val (frame, visible) = footprints[index]
                remaining.clear()
                remaining.or(visible)
                remaining.andNot(mask)
                remaining.cardinality() * (1.0 + frame.quality.coerceIn(0.0, 8.0) / 12)
            } ?: break
            val (frame, visible) = footprints.removeAt(strongest)
            if (mask.cardinality() == samples.size) break
            val before = mask.cardinality()
            mask.or(visible)
            if (mask.cardinality() == before) break
            composition += frame
        }
        return Result(tracking, composition.sortedBy { it.ptsUs }, 100.0 * mask.cardinality() / samples.size)
    }

    private fun sphericalSamples(): List<Vec> = List(2048) { index ->
        val z = 1.0 - 2 * (index + 0.5) / 2048
        val radius = sqrt(1 - z * z)
        val azimuth = index * Math.PI * (3 - sqrt(5.0))
        Vec(radius * kotlin.math.cos(azimuth), radius * kotlin.math.sin(azimuth), z)
    }

    private fun distance(a: Quaternion, b: Quaternion): Double {
        val dot = a.w * b.w + a.x * b.x + a.y * b.y + a.z * b.z
        return Math.toDegrees(2 * acos(abs(dot).coerceIn(0.0, 1.0)))
    }
}
