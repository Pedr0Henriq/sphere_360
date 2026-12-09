package com.example.sphere_360

import kotlin.math.abs

/**
 * The AVC encoder forbids B frames and emits strictly increasing PTS. Some MP4
 * muxers round each sample duration to a 90 kHz track tick, accumulating drift
 * across the recording. Only map by sample index after verifying every interval.
 */
internal class VideoContainerTimeline(
    private val encoder: List<Long>,
    private val container: List<Long>,
) {
    val maxOffsetUs: Long? = if (encoder.size == container.size && encoder.isNotEmpty()) {
        encoder.indices.maxOf { abs(container[it] - encoder[it]) }
    } else null
    val maxIntervalErrorUs: Long? = if (encoder.size == container.size && encoder.size >= 2) {
        (1 until encoder.size).maxOf {
            abs((container[it] - container[it - 1]) - (encoder[it] - encoder[it - 1]))
        }
    } else null

    private val shortestEncoderIntervalUs = (1 until encoder.size).minOfOrNull {
        encoder[it] - encoder[it - 1]
    }

    val valid = encoder.size == container.size && encoder.isNotEmpty() &&
        abs(container.first() - encoder.first()) <= MAX_START_ERROR_US &&
        strictlyIncreasing(encoder) && strictlyIncreasing(container) &&
        (maxIntervalErrorUs ?: 0) <= minOf(MAX_INTERVAL_ERROR_US,
            shortestEncoderIntervalUs?.div(8) ?: MAX_INTERVAL_ERROR_US)

    fun encoderIndex(containerPtsUs: Long): Int? =
        if (valid) container.binarySearch(containerPtsUs).takeIf { it >= 0 } else null

    private fun strictlyIncreasing(times: List<Long>): Boolean =
        (1 until times.size).all { times[it] > times[it - 1] }

    private companion object {
        const val MAX_START_ERROR_US = 15L
        // Android's muxer also makes periodic multi-tick duration adjustments.
        // A quarter millisecond covers those corrections while the relative
        // bound keeps this well below a frame interval.
        const val MAX_INTERVAL_ERROR_US = 250L
    }
}
