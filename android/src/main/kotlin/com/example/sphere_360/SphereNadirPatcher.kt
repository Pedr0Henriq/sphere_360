package com.example.sphere_360

import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Cobre a base (nadir) da projeção equiretangular com um patch suave usando a
 * cor média do anel imediatamente acima, ocultando pernas/pés do operador e
 * paralaxe extrema do chão sem introduzir degraus bruscos.
 */
internal object SphereNadirPatcher {
    data class Result(
        val applied: Boolean,
        val patchDegrees: Double,
        val featherDegrees: Double,
        val modifiedPixels: Int,
        val fillColor: Int,
    )

    fun apply(
        pixels: IntArray,
        covered: BooleanArray,
        width: Int,
        height: Int,
        patchDegrees: Double = 16.0,
        featherDegrees: Double = 4.0,
        sampleRingDegrees: Double = 6.0,
    ): Result {
        if (width <= 0 || height <= 0 || pixels.size < width * height || patchDegrees <= 0.0) {
            return Result(false, patchDegrees, featherDegrees, 0, 0xff000000.toInt())
        }

        val clampedPatch = patchDegrees.coerceIn(0.0, 45.0)
        val clampedFeather = featherDegrees.coerceIn(0.0, 15.0)
        val clampedSample = sampleRingDegrees.coerceIn(1.0, 20.0)

        // Na projeção equiretangular, y = 0 é +90° (zenith) e y = height - 1 é -90° (nadir).
        // A distância angular até o nadir é (height - 1 - y) / height * 180°.
        val patchRows = ((clampedPatch / 180.0) * height).roundToInt().coerceIn(1, height / 2)
        val featherRows = ((clampedFeather / 180.0) * height).roundToInt().coerceAtLeast(0)
        val sampleRows = ((clampedSample / 180.0) * height).roundToInt().coerceAtLeast(1)

        val patchStartY = (height - patchRows).coerceIn(0, height - 1)
        val featherStartY = (patchStartY - featherRows).coerceIn(0, patchStartY)
        val sampleStartY = (featherStartY - sampleRows).coerceIn(0, featherStartY)

        val fillColor = computeReferenceRingColor(
            pixels = pixels,
            covered = covered,
            width = width,
            startY = sampleStartY,
            endY = max(sampleStartY + 1, featherStartY),
        )
        val fillR = (fillColor shr 16) and 0xff
        val fillG = (fillColor shr 8) and 0xff
        val fillB = fillColor and 0xff

        var modified = 0
        for (y in featherStartY until height) {
            val alpha = when {
                y >= patchStartY -> 1.0
                featherRows <= 0 -> 1.0
                else -> {
                    val t = (y - featherStartY).toDouble() / featherRows.toDouble()
                    // Smoothstep para evitar linha visível na transição do nadir.
                    val clamped = t.coerceIn(0.0, 1.0)
                    clamped * clamped * (3.0 - 2.0 * clamped)
                }
            }
            if (alpha <= 0.0) continue

            // Leve vinheta em direção ao polo sul (-90°) para acabamento natural.
            val poleProgress = ((y - patchStartY).toDouble() / max(1, patchRows).toDouble())
                .coerceIn(0.0, 1.0)
            val shade = 1.0 - 0.12 * poleProgress
            val targetR = (fillR * shade).roundToInt().coerceIn(0, 255)
            val targetG = (fillG * shade).roundToInt().coerceIn(0, 255)
            val targetB = (fillB * shade).roundToInt().coerceIn(0, 255)

            val rowOffset = y * width
            for (x in 0 until width) {
                val index = rowOffset + x
                val original = pixels[index]
                val blended = if (alpha >= 0.999) {
                    (0xff shl 24) or (targetR shl 16) or (targetG shl 8) or targetB
                } else {
                    val origR = (original shr 16) and 0xff
                    val origG = (original shr 8) and 0xff
                    val origB = original and 0xff
                    val r = (origR + (targetR - origR) * alpha).roundToInt().coerceIn(0, 255)
                    val g = (origG + (targetG - origG) * alpha).roundToInt().coerceIn(0, 255)
                    val b = (origB + (targetB - origB) * alpha).roundToInt().coerceIn(0, 255)
                    (0xff shl 24) or (r shl 16) or (g shl 8) or b
                }
                if (blended != original) {
                    pixels[index] = blended
                    modified++
                }
            }
        }

        return Result(
            applied = true,
            patchDegrees = clampedPatch,
            featherDegrees = clampedFeather,
            modifiedPixels = modified,
            fillColor = fillColor,
        )
    }

    private fun computeReferenceRingColor(
        pixels: IntArray,
        covered: BooleanArray,
        width: Int,
        startY: Int,
        endY: Int,
    ): Int {
        var rSum = 0L
        var gSum = 0L
        var bSum = 0L
        var count = 0L
        val safeEnd = min(endY, pixels.size / width)
        for (y in startY until safeEnd) {
            val rowOffset = y * width
            for (x in 0 until width) {
                val index = rowOffset + x
                if (index < covered.size && !covered[index]) continue
                val color = pixels[index]
                rSum += (color shr 16) and 0xff
                gSum += (color shr 8) and 0xff
                bSum += color and 0xff
                count++
            }
        }
        if (count == 0L) {
            return (0xff shl 24) or (48 shl 16) or (48 shl 8) or 48
        }
        val r = (rSum / count).toInt().coerceIn(0, 255)
        val g = (gSum / count).toInt().coerceIn(0, 255)
        val b = (bSum / count).toInt().coerceIn(0, 255)
        return (0xff shl 24) or (r shl 16) or (g shl 8) or b
    }
}
