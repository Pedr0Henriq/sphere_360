package com.example.sphere_360

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

internal class SphereNadirPatcherTest {
    private fun rgb(r: Int, g: Int, b: Int): Int =
        (0xff shl 24) or ((r and 0xff) shl 16) or ((g and 0xff) shl 8) or (b and 0xff)

    @Test
    fun patchesNadirRegionUsingReferenceRingColorAndPreservesUpperHemisphere() {
        val width = 36
        val height = 180
        val skyColor = rgb(30, 120, 220)
        val floorColor = rgb(140, 110, 90)
        val shoesColor = rgb(20, 20, 20)

        val pixels = IntArray(width * height) { index ->
            val y = index / width
            when {
                y < 90 -> skyColor
                y < 164 -> floorColor
                else -> shoesColor
            }
        }
        val covered = BooleanArray(width * height) { true }

        val result = SphereNadirPatcher.apply(
            pixels = pixels,
            covered = covered,
            width = width,
            height = height,
            patchDegrees = 16.0,
            featherDegrees = 4.0,
            sampleRingDegrees = 6.0,
        )

        assertTrue(result.applied)
        assertEquals(floorColor, result.fillColor)
        assertTrue(result.modifiedPixels > 0)
        // Hemisfério superior permanece intacto.
        assertEquals(skyColor, pixels[10 * width + 5])
        // Base (onde estavam os pés escuros) passa a usar a cor amostrada do piso com vinheta suave.
        val bottomPixel = pixels[(height - 1) * width + 5]
        val bottomR = (bottomPixel shr 16) and 0xff
        assertTrue(bottomR in 115..140, "Esperava canal R próximo do piso (~123), obtido $bottomR")
    }

    @Test
    fun returnsUnappliedWhenPatchDegreesIsZero() {
        val pixels = IntArray(16) { rgb(100, 100, 100) }
        val covered = BooleanArray(16) { true }

        val result = SphereNadirPatcher.apply(
            pixels = pixels,
            covered = covered,
            width = 4,
            height = 4,
            patchDegrees = 0.0,
        )

        assertFalse(result.applied)
        assertEquals(0, result.modifiedPixels)
    }
}
