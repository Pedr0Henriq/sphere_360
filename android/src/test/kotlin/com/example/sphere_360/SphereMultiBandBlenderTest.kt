package com.example.sphere_360

import kotlin.math.abs
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

class SphereMultiBandBlenderTest {
    @Test
    fun multiBandBlenderSmoothsIlluminationStepAcrossSeamAndWrapBoundary() {
        val w = 64
        val h = 32
        val n = w * h
        val blender = SphereMultiBandBlender(w, h, levels = 4)

        val valid = BooleanArray(n) { true }
        val rA = FloatArray(n) { 0.30f }
        val gA = FloatArray(n) { 0.30f }
        val bA = FloatArray(n) { 0.30f }
        val wA = FloatArray(n) { i -> if (i % w < w / 2) 1f else 0f }

        val rB = FloatArray(n) { 0.70f }
        val gB = FloatArray(n) { 0.70f }
        val bB = FloatArray(n) { 0.70f }
        val wB = FloatArray(n) { i -> if (i % w >= w / 2) 1f else 0f }

        blender.feed(rA, gA, bA, valid, wA)
        blender.feed(rB, gB, bB, valid, wB)
        val (outR, _, _) = blender.blend()

        val row = (h / 2) * w
        // Longe da emenda preserva a iluminação original.
        assertTrue(outR[row + w / 4] < 0.42f)
        assertTrue(outR[row + 3 * w / 4] > 0.58f)
        // Na emenda central (x = w/2) o salto entre pixels adjacentes é suavizado (< 0.15 em vez de 0.40).
        val centerStep = abs(outR[row + w / 2] - outR[row + w / 2 - 1])
        assertTrue(centerStep < 0.15f, "Salto na emenda central muito alto: $centerStep")
        // Na borda periódica (x = 0 vs x = w - 1) também há suavização contínua.
        val wrapStep = abs(outR[row] - outR[row + w - 1])
        assertTrue(wrapStep < 0.15f, "Salto na borda 0°/360° muito alto: $wrapStep")
    }

    @Test
    fun fillMicroHolesPatchesIsolatedTriangleAboveNadirAndPreservesNadirRegion() {
        val w = 40
        val h = 40
        val gray = (0xff shl 24) or (180 shl 16) or (180 shl 8) or 180
        val pixels = IntArray(w * h) { gray }
        val covered = BooleanArray(w * h) { true }

        // Micro-buraco isolado no meio (y = 10..12, x = 10..12)
        for (y in 10..12) for (x in 10..12) {
            val p = y * w + x
            pixels[p] = 0
            covered[p] = false
        }
        // Buraco no nadir (y = 38, abaixo de 0.85 * 40 = 34) não deve ser tocado
        pixels[38 * w + 20] = 0
        covered[38 * w + 20] = false

        val filledCount = SphereMultiBandBlender.fillMicroHoles(
            pixels = pixels,
            covered = covered,
            width = w,
            height = h,
            maxRadius = 10,
        )

        assertEquals(9, filledCount)
        assertEquals(gray, pixels[11 * w + 11])
        assertEquals(0, pixels[38 * w + 20])
        // `covered` original não é alterado para manter métricas de cobertura honestas.
        assertFalse(covered[11 * w + 11])
    }
}
