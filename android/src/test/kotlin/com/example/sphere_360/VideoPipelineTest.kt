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
    fun temporalRecoveryWindowsPreserveExactEndpointsAndSkipLongIntervals() {
        val pts = setOf(41_686_466L,41_786_433L,42_786_100L,42_886_066L,
            101_100_722L,101_200_688L,136_989_088L,137_089_055L,
            145_086_500L,145_186_466L,146_685_966L,146_785_933L)
        val windows = VideoTemporalRecovery.windows(pts)
        assertEquals(4,windows.size)
        pts.forEach { point -> assertEquals(1,windows.count { point in it }) }
        assertTrue(windows.none { 80_000_000L in it })
        assertEquals(41_686_466L,windows.first().first)
        assertEquals(146_785_933L,windows.last().last)
        assertTrue(VideoTemporalRecovery.windows(emptySet()).isEmpty())
    }

    @Test
    fun videoRotationEstimatorHandlesGeneralAxisLargeRotationAndOutliers() {
        val half = Math.toRadians(145.0/2)
        val axis = SpherePoseRefiner.Vec(1.0,2.0,3.0).normalized()
        val expected = SpherePoseRefiner.Quaternion(cos(half),axis.x*sin(half),axis.y*sin(half),axis.z*sin(half))
        val rays = (-3..3).flatMap { x -> (-2..2).map { y ->
            SpherePoseRefiner.Vec(x*.2,y*.2,-1.0).normalized()
        } }
        val targets = rays.mapIndexed { i, ray -> if (i%5==0) ray else expected.rotate(ray) }
        val estimate = checkNotNull(VideoRotationEstimator.estimate(rays,targets,313))
        assertTrue(SpherePoseRefiner().angleForTest(expected,estimate.rotation)<.001)
        assertEquals(28,estimate.inliers.size)
        estimate.inliers.forEach { i ->
            val dot=estimate.rotation.rotate(rays[i]).dot(targets[i]).coerceIn(-1.0,1.0)
            assertTrue(Math.toDegrees(kotlin.math.acos(dot))<=2.0)
        }
    }

    @Test
    fun videoRotationFitConvergesForNarrowClustersAndRechecksRefittedInliers() {
        val half = Math.toRadians(24.0/2)
        val expected = SpherePoseRefiner.Quaternion(cos(half), 0.0, sin(half), 0.0)
        val rays = (-4..4).flatMap { x -> (-2..2).map { y ->
            SpherePoseRefiner.Vec(.2 + x*.004, .1+y*.004, -1.0).normalized()
        } }
        val targets = rays.map(expected::rotate)
        val fit = VideoRotationEstimator.fit(rays, targets)
        val refiner = SpherePoseRefiner()
        assertTrue(refiner.angleForTest(expected, fit) < .0001)
        val estimate = checkNotNull(VideoRotationEstimator.estimate(rays, targets, 123))
        assertEquals(rays.size, estimate.inliers.size)
        assertTrue(refiner.angleForTest(expected, estimate.rotation) < .0001)
        estimate.inliers.forEach {
            val dot = estimate.rotation.rotate(rays[it]).dot(targets[it]).coerceIn(-1.0, 1.0)
            assertTrue(Math.toDegrees(kotlin.math.acos(dot)) <= 2.0)
        }
    }

    @Test
    fun gyroConfidenceDistinguishesFusionJumpFromFastMotionAndMissingSamples() {
        fun yaw(degrees: Double): SpherePoseRefiner.Quaternion {
            val half = Math.toRadians(degrees/2)
            return SpherePoseRefiner.Quaternion(cos(half), 0.0, 0.0, sin(half))
        }
        val slow = (0..10).map { VideoSensorConfidence.Speed(it*10_000_000L, 30.0) }
        val fast = (0..10).map { VideoSensorConfidence.Speed(it*10_000_000L, 147.5) }
        val jump = VideoSensorConfidence.assess(identity, yaw(12.27), 0L, 100_000_000L, slow)
        assertEquals(true, jump["orientationDiscontinuitySuspected"])
        assertEquals(3.0, jump["gyroArcLengthDegrees"] as Double, 1e-10)
        assertEquals(false, VideoSensorConfidence.assess(identity, yaw(14.75), 0L, 100_000_000L, fast)["orientationDiscontinuitySuspected"])
        val missing = VideoSensorConfidence.assess(identity, yaw(12.27), 0L, 100_000_000L, listOf(slow.first(), slow.last()))
        assertEquals(false, missing["gyroIntervalReliable"])
        assertNull(missing["gyroArcLengthDegrees"])
        assertEquals(false, missing["orientationDiscontinuitySuspected"])
    }

    @Test
    fun gyroIntegrationClipsToExposureEndpointsWithoutExtrapolation() {
        val speeds = listOf(VideoSensorConfidence.Speed(0, 0.0), VideoSensorConfidence.Speed(20_000_000, 100.0))
        val evidence = VideoSensorConfidence.assess(identity, identity, 5_000_000, 15_000_000, speeds)
        assertEquals(.5, evidence["gyroArcLengthDegrees"] as Double, 1e-10)
        assertEquals(false, VideoSensorConfidence.assess(identity, identity, -1, 15_000_000, speeds)["gyroIntervalReliable"])
    }

    @Test
    fun sensorPriorPreventsSmallTemporalBiasFromPropagatingAcrossAnEntireSweep() {
        val poses = List(120) { identity }
        val half = Math.toRadians(.5 / 2)
        val bias = SpherePoseRefiner.Quaternion(cos(half), 0.0, 0.0, sin(half))
        val edges = (0 until 119).map { SpherePoseRefiner.RelativeConstraint(it, it + 1, bias, 48) }
        val refiner = SpherePoseRefiner(SpherePoseRefiner.Config(iterations = 28, sensorRegularization = .07))
        val sweepPrior = refiner.optimizeConstraints(poses, edges)
        val localPrior = VideoRotationRefinement.optimize(poses, edges)
        assertTrue(sweepPrior.maxOf { refiner.angleForTest(identity, it) } > 8)
        assertTrue(localPrior.maxOf { refiner.angleForTest(identity, it) } < 8)
        assertEquals(identity, localPrior.first())
        assertTrue(localPrior.drop(1).any { refiner.angleForTest(identity, it) > .1 })
    }

    @Test
    fun rectangularOverlapIncludesSensorRotationAndSymmetry() {
        val k = SpherePoseRefiner.Intrinsics(145.0, 145.0, 160.0, 90.0)
        val landscape = VideoVisualGeometry(k, 0)
        val portrait = VideoVisualGeometry(k, 90)
        val half = Math.toRadians(50.0 / 2)
        val yaw = SpherePoseRefiner.Quaternion(cos(half), 0.0, sin(half), 0.0)
        assertEquals(1.0, portrait.overlap(identity, identity), 1e-10)
        assertTrue(landscape.overlap(identity, yaw) > portrait.overlap(identity, yaw))
        assertEquals(portrait.overlap(identity, yaw), portrait.overlap(yaw, identity), 1e-10)
        assertEquals(0.0, portrait.overlap(identity, SpherePoseRefiner.Quaternion(0.0, 0.0, 1.0, 0.0)))
        val center = portrait.bearing(160.0, 90.0)
        assertEquals(-1.0, center.z, 1e-10)
        // High resolution observations must be scaled with their intrinsics.
        val high = VideoVisualGeometry(SpherePoseRefiner.Intrinsics(580.0, 580.0, 640.0, 360.0), 90)
        assertEquals(portrait.bearing(200.0, 100.0), high.bearing(800.0, 400.0))
    }

    @Test
    fun visualValidationExplainsTheRealSessionWithoutFalsifyingLoopDetection() {
        val reasons = VideoRefinementValidation.rejectionReasons(
            2271, 9, 9, .620813, .422842, true, listOf(.2, 8.0, 9.1),
        )
        assertEquals(listOf("disconnected_graph", "excessive_angular_corrections"), reasons)
    }

    @Test
    fun visualValidationRequiresConnectivityLoopsAndEveryComponentToImprove() {
        fun reasons(edges: Int = 10, loops: Int = 1, components: Int = 1,
                    after: Double = .4, componentOk: Boolean = true,
                    correction: Double = 7.99) = VideoRefinementValidation.rejectionReasons(
            edges, loops, components, .6, after, componentOk, listOf(correction),
        )
        assertTrue(reasons().isEmpty())
        assertTrue("no_visual_correspondences" in reasons(edges = 0))
        assertTrue("no_loop_closure" in reasons(loops = 0))
        assertTrue("disconnected_graph" in reasons(components = 2))
        assertTrue("residual_increased" in reasons(after = .7))
        assertTrue("residual_increased" in reasons(componentOk = false))
        assertTrue("residual_increased" in reasons(after = Double.NaN))
        assertTrue("excessive_angular_corrections" in reasons(correction = 8.0))
    }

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
