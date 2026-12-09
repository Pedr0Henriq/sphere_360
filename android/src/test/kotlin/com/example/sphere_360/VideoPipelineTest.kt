package com.example.sphere_360

import kotlin.math.cos
import kotlin.math.sin
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue

internal class VideoPipelineTest {
    private val identity = SpherePoseRefiner.Quaternion(1.0, 0.0, 0.0, 0.0)

    @Test
    fun containerTimelineAcceptsAccumulatedTickRounding() {
        val encoder = List(6801) { it * 33_324L }
        val container = List(6801) { ((it * 2999L + it / 350 * 10) * 1_000_000 + 45_000) / 90_000 }
        val timeline = VideoContainerTimeline(encoder, container)
        assertTrue(timeline.valid)
        assertTrue(timeline.maxOffsetUs!! > 5_000)
        assertTrue(timeline.maxIntervalErrorUs!! in 100..120)
        assertEquals(6800, timeline.encoderIndex(container.last()))
        assertNull(timeline.encoderIndex(container.last() - 3))
    }

    @Test
    fun containerTimelineRejectsMissingDuplicatedAndOutOfOrderSamples() {
        val encoder = listOf(0L, 33_333L, 66_666L, 99_999L)
        assertEquals(false, VideoContainerTimeline(encoder, encoder.dropLast(1)).valid)
        assertEquals(false, VideoContainerTimeline(encoder, listOf(0, 33_333, 33_333, 99_999)).valid)
        assertEquals(false, VideoContainerTimeline(encoder, listOf(0, 66_666, 33_333, 99_999)).valid)
        assertEquals(false, VideoContainerTimeline(encoder, listOf(0, 33_333, 72_000, 99_999)).valid)
    }

    @Test
    fun encoderPtsMatchesOnlyExposuresWithinMicrosecondPrecision() {
        val exposures = listOf(8_765_000_123L, 8_800_000_876L, 8_833_333_333L)
        assertEquals(0, VideoTimestampMatch.find(exposures, 8_765_000))
        assertEquals(1, VideoTimestampMatch.find(exposures, 8_800_001))
        assertNull(VideoTimestampMatch.find(exposures, 8_816_000))
        assertNull(VideoTimestampMatch.find(listOf(1_000_200L, 1_001_200L), 1_001))
    }

    @Test
    fun keyframeSelectionRejectsDuplicateCoverageAndPrefersSharperFrame() {
        val selector = VideoKeyframeSelection(42.0)
        selector.add(VideoFrameCandidate(0L, identity, 2.0, .5, .02, 1.0))
        selector.add(VideoFrameCandidate(90_000L, identity, 40.0, .01, .10, .03))
        selector.add(VideoFrameCandidate(600_000L, identity, 3.0, .5, .02, 1.0))
        val result = selector.finish()
        assertEquals(listOf(90_000L, 600_000L), result.tracking.map { it.ptsUs })
        assertEquals(listOf(90_000L), result.composition.map { it.ptsUs })
        assertTrue(result.sampledCoveragePercent!! in 10.0..17.0)
    }

    @Test
    fun ransacEstimatesTheForwardRotationOfCalibratedRays() {
        val half = Math.toRadians(6.0)
        val expected = SpherePoseRefiner.Quaternion(cos(half), 0.0, sin(half), 0.0)
        val rays = (-3..3).flatMap { x ->
            (-2..2).map { y ->
                SpherePoseRefiner.Vec(x * .24, y * .22, -1.0).normalized()
            }
        }
        val refiner = SpherePoseRefiner()
        val estimate = checkNotNull(refiner.estimateRotation(rays, rays.map(expected::rotate), 3))
        assertEquals(rays.size, estimate.inliers.size)
        assertTrue(refiner.angleForTest(estimate.rotation, expected) < 0.5)
    }

    @Test
    fun loopConstraintReducesDriftWithoutMovingTheAnchor() {
        val refiner = SpherePoseRefiner(SpherePoseRefiner.Config(sensorRegularization = 0.0, iterations = 30))
        val drift = (0..4).map { i ->
            val half = Math.toRadians(i * 92.0 / 2)
            SpherePoseRefiner.Quaternion(cos(half), 0.0, 0.0, sin(half))
        }
        val expected = SpherePoseRefiner.Quaternion(cos(-Math.PI / 4), 0.0, 0.0, sin(-Math.PI / 4))
        val edges = (0..3).map { SpherePoseRefiner.RelativeConstraint(it, it + 1, expected, 28) } +
            SpherePoseRefiner.RelativeConstraint(0, 4, identity, 40)
        val refined = refiner.optimizeConstraints(drift, edges)
        assertEquals(identity, refined.first())
        assertTrue(refiner.angleForTest(refined.last(), identity) < 0.1)
    }
}
