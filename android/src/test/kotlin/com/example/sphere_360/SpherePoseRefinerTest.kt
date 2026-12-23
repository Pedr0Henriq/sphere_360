package com.example.sphere_360

import kotlin.math.cos
import kotlin.math.sin
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

internal class SpherePoseRefinerTest {
    private val identity = SpherePoseRefiner.Quaternion(1.0, 0.0, 0.0, 0.0)

    @Test
    fun defaultConfigAllowsAccumulatedDriftAcrossFullLoop() {
        val config = SpherePoseRefiner.Config()
        assertEquals(18.0, config.maxSensorDeviationDegrees, 1e-9)
        assertEquals(30.0, config.maxCorrectionDegrees, 1e-9)
    }

    @Test
    fun disabledModePreservesInputQuaternionsAndReportsExplicitStatus() {
        val input = listOf(
            SpherePoseRefiner.InputFrame(java.io.File("missing-a.jpg"), identity, intrinsics()),
            SpherePoseRefiner.InputFrame(java.io.File("missing-b.jpg"), axisAngle(0.0, 1.0, 0.0, 3.0), intrinsics()),
        )
        val result = SpherePoseRefiner().refine(input, SpherePoseRefinementMode.DISABLED)
        assertEquals("DISABLED", result.status)
        assertEquals("mode_disabled", result.fallbackReason)
        val refiner = SpherePoseRefiner()
        input.indices.forEach { index ->
            assertEquals(0.0, refiner.angleForTest(input[index].quaternion, result.quaternions[index]), 1e-9)
        }
    }

    @Test
    fun graphOptimizationReducesKnownTwoDegreePosePerturbation() {
        val perturbed = axisAngle(0.0, 1.0, 0.0, 2.0)
        val refiner = SpherePoseRefiner(SpherePoseRefiner.Config(sensorRegularization = 0.0, iterations = 8))
        val refined = refiner.optimizeForTest(
            listOf(identity, perturbed),
            listOf(SpherePoseRefiner.RelativeConstraint(0, 1, identity, 32)),
        )
        assertTrue(refiner.angleForTest(refined[1], identity) < 2.0)
        assertTrue(refiner.angleForTest(refined[1], perturbed) > 0.0)
        assertEquals(0.0, refiner.angleForTest(refined[0], identity), 1e-9)
    }

    @Test
    fun estimateRotationRecoversLargeThirtyDegreeRotationWithFullInliers() {
        val refiner = SpherePoseRefiner()
        val expected = axisAngle(0.2, 1.0, -0.1, 30.0)
        val from = (0 until 24).map { idx ->
            val u = -0.5 + (idx % 6) * 0.2
            val v = -0.3 + (idx / 6) * 0.2
            SpherePoseRefiner.Vec(u, v, -1.0).normalized()
        }
        val to = from.map { expected.rotate(it) }

        val estimated = refiner.estimateRotationForTest(from, to)
        assertTrue(estimated != null, "estimateRotation deveria recuperar rotação de 30°")
        val (rotation, inliers) = estimated!!
        assertEquals(from.size, inliers)
        assertTrue(
            refiner.angleForTest(rotation, expected) < 0.05,
            "Erro angular deveria ser < 0.05°, obtido ${refiner.angleForTest(rotation, expected)}",
        )
    }

    @Test
    fun quaternionRotationPreservesUnitVectorAndDirectionConvention() {
        val quarterTurn = axisAngle(0.0, 1.0, 0.0, 90.0)
        val rotated = quarterTurn.rotate(SpherePoseRefiner.Vec(0.0, 0.0, -1.0))
        assertEquals(-1.0, rotated.x, 1e-9)
        assertEquals(0.0, rotated.y, 1e-9)
        assertEquals(0.0, rotated.z, 1e-9)
        assertEquals(1.0, kotlin.math.sqrt(rotated.x * rotated.x + rotated.y * rotated.y + rotated.z * rotated.z), 1e-9)
    }

    private fun intrinsics() = SpherePoseRefiner.Intrinsics(500.0, 500.0, 320.0, 240.0)

    private fun axisAngle(x: Double, y: Double, z: Double, degrees: Double): SpherePoseRefiner.Quaternion {
        val half = Math.toRadians(degrees) / 2.0
        val norm = kotlin.math.sqrt(x*x + y*y + z*z)
        return SpherePoseRefiner.Quaternion(cos(half), x/norm*sin(half), y/norm*sin(half), z/norm*sin(half))
    }
}
