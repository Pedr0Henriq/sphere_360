package com.example.sphere_360

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue

internal class SphereSeamComposerTest {
    @Test
    fun seamFeatherUsesPeriodicHorizontalBoundary() {
        val max = IntArray(8) { 0x00101010 }
        val blend = IntArray(8) { 0x00f0f0f0 }
        val labels = intArrayOf(1, 1, 1, 1, 2, 2, 2, 2)

        val result = SphereSeamComposer.compose(
            maxPixels = max,
            blendPixels = blend,
            sourceIndices = labels,
            width = 8,
            height = 1,
            strategy = SphereCompositionStrategy.MAX_FEATHER,
            bandWidth = 2,
        )

        assertTrue(result.seamPixels > 0)
        assertTrue(result.featherPixels > 0)
        assertEquals(max.size, result.pixels.size)
    }

    @Test
    fun legacyAndMaxRemainExplicitlyAvailable() {
        val max = intArrayOf(0x00000001, 0x00000002)
        val blend = intArrayOf(0x00000003, 0x00000004)
        val labels = intArrayOf(0, 1)
        assertEquals(
            max.toList(),
            SphereSeamComposer.compose(
                max,
                blend,
                labels,
                2,
                1,
                SphereCompositionStrategy.MAX,
            ).pixels.toList(),
        )
        assertEquals(
            blend.toList(),
            SphereSeamComposer.compose(
                max,
                blend,
                labels,
                2,
                1,
                SphereCompositionStrategy.BLEND_LEGACY,
            ).pixels.toList(),
        )
    }

    @Test
    fun featherKeepsOpaquePixelsAndUsesRgbDistance() {
        val max = intArrayOf(0xff101010.toInt(), 0xff101010.toInt())
        val blend = intArrayOf(0xffeeeeee.toInt(), 0xffeeeeee.toInt())
        val result = SphereSeamComposer.compose(
            max,
            blend,
            intArrayOf(0, 1),
            2,
            1,
            SphereCompositionStrategy.MAX_FEATHER,
            1,
        )

        assertTrue(result.pixels.all { (it ushr 24) == 0xff })
        assertTrue(result.meanBlendDistanceRgb > 0.0)
        assertEquals(0, result.artificiallyDarkenedPixels)
    }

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
        assertTrue(gains.all { it in 0.90..1.12 })
    }
}
