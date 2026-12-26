package com.example.sphere_360

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

internal class SphereSeamComposerTest {
    @Test
    fun globalExposureGainsPropagateAcrossChainWithoutFrameZeroOverlap() {
        // Frame 0 overlaps 1, 1 overlaps 2, 2 overlaps 3 (frame 3 has no overlap with 0).
        // Suppose frame 3 is 20% darker than frame 2 (ln(1/0.8) = +0.2231).
        val step = kotlin.math.ln(1.0 / 0.8)
        val gains = SphereReferencePanoramaGenerator.solveGlobalExposureGains(
            count = 4,
            pairLogRatios = listOf(
                Triple(0, 1, 0.0),
                Triple(1, 2, 0.0),
                Triple(2, 3, step),
            ),
        )
        assertEquals(4, gains.size)
        // Frame 3 should be brightened relative to frame 2 even without overlapping frame 0.
        assertTrue(gains[3] > gains[2] * 1.08)
        assertTrue(gains.all { it in 0.75..1.33 })
    }

    @Test
    fun seamRefinementMovesBoundaryOutOfHighContrastParallaxObject() {
        val width = 20
        val height = 10
        val count = width * height
        val white = 0xfff0f0f0.toInt()
        val dark = 0xff101010.toInt()

        // Both frames cover the whole strip with matching smooth white background,
        // except a conflicting dark object right at the initial seam (x = 9..11).
        val pixelsA = IntArray(count) { white }
        val pixelsB = IntArray(count) { white }
        val validA = BooleanArray(count) { true }
        val validB = BooleanArray(count) { true }
        val scoreA = FloatArray(count) { p -> 1f - (p % width).toFloat() / width }
        val scoreB = FloatArray(count) { p -> (p % width).toFloat() / width }
        for (y in 2..7) {
            for (x in 9..11) {
                pixelsA[y * width + x] = dark
            }
        }
        val generator = SphereReferencePanoramaGenerator()
        val projected = listOf(
            SphereReferencePanoramaGenerator.LowProjection(pixelsA, validA, scoreA),
            SphereReferencePanoramaGenerator.LowProjection(pixelsB, validB, scoreB),
        )
        val labels = generator.computeCoarseSeamLabels(projected, width, height)
        generator.refineSeamLabels(projected, labels, width, height, iterations = 4)
        // The seam should no longer slice right through the middle of the dark object (x=9 vs x=10).
        var cutsInsideObject = 0
        for (y in 3..6) {
            if (labels[y * width + 9] != labels[y * width + 10]) cutsInsideObject++
        }
        assertEquals(0, cutsInsideObject)
    }
}
