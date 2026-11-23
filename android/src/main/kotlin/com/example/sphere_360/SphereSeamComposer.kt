package com.example.sphere_360

import kotlin.math.max
import kotlin.math.min

/**
 * Composição determinística de emendas sobre os mesmos mapas geométricos do
 * gerador. A seleção MAX fornece a fonte inicial; o BLEND só é aplicado numa
 * banda estreita ao redor das fronteiras, reduzindo ghosting fora da emenda.
 */
internal object SphereSeamComposer {
    data class Result(
        val pixels: IntArray,
        val seamPixels: Int,
        val featherPixels: Int,
        val pixelsModified: Int,
        val invalidPixels: Int,
        val artificiallyDarkenedPixels: Int,
        val meanBlendDistanceRgb: Double,
    )

    fun compose(
        maxPixels: IntArray,
        blendPixels: IntArray,
        sourceIndices: IntArray,
        width: Int,
        height: Int,
        strategy: SphereCompositionStrategy,
        bandWidth: Int = 8,
    ): Result {
        val invalidPixels = sourceIndices.count { it < 0 }
        if (strategy == SphereCompositionStrategy.MAX) {
            return Result(maxPixels.copyOf(), 0, 0, 0, invalidPixels, 0, 0.0)
        }
        if (strategy == SphereCompositionStrategy.BLEND_LEGACY) {
            return Result(blendPixels.copyOf(), 0, 0, 0, invalidPixels, 0, 0.0)
        }

        val output = maxPixels.copyOf()
        var seamPixels = 0
        var featherPixels = 0
        var distanceSum = 0.0
        var pixelsModified = 0
        var artificiallyDarkenedPixels = 0
        val radius = max(1, bandWidth)
        for (y in 0 until height) {
            for (x in 0 until width) {
                val index = y * width + x
                val source = sourceIndices[index]
                if (source < 0) continue
                val distance = boundaryDistance(sourceIndices, source, x, y, width, height, radius)
                if (distance == 1) seamPixels++
                if (distance > radius) continue
                val blendAmount = (1.0 - (distance - 1).toDouble() / radius)
                    .coerceIn(0.0, 1.0)
                if (blendAmount <= 0.0) continue
                val mixed = mix(maxPixels[index], blendPixels[index], blendAmount)
                if (mixed != maxPixels[index]) pixelsModified++
                if (isArtificiallyDarkened(mixed, maxPixels[index], blendPixels[index])) {
                    artificiallyDarkenedPixels++
                }
                output[index] = mixed
                featherPixels++
                distanceSum += rgbDistance(maxPixels[index], blendPixels[index])
            }
        }
        return Result(
            pixels = output,
            seamPixels = seamPixels,
            featherPixels = featherPixels,
            pixelsModified = pixelsModified,
            invalidPixels = invalidPixels,
            artificiallyDarkenedPixels = artificiallyDarkenedPixels,
            meanBlendDistanceRgb = if (featherPixels == 0) 0.0 else distanceSum / featherPixels,
        )
    }

    private fun boundaryDistance(
        labels: IntArray,
        source: Int,
        x: Int,
        y: Int,
        width: Int,
        height: Int,
        radius: Int,
    ): Int {
        var best = radius + 1
        for (offset in 1..radius) {
            val candidates = intArrayOf(
                y * width + ((x - offset + width) % width),
                y * width + ((x + offset) % width),
                max(0, y - offset) * width + x,
                min(height - 1, y + offset) * width + x,
            )
            if (candidates.any { labels[it] >= 0 && labels[it] != source }) {
                best = offset
                break
            }
        }
        return best
    }

    private fun mix(first: Int, second: Int, amount: Double): Int {
        val firstR = first shr 16 and 0xff
        val firstG = first shr 8 and 0xff
        val firstB = first and 0xff
        val secondR = second shr 16 and 0xff
        val secondG = second shr 8 and 0xff
        val secondB = second and 0xff
        return (0xff shl 24) or
            ((firstR + (secondR - firstR) * amount).toInt().coerceIn(0, 255) shl 16) or
            ((firstG + (secondG - firstG) * amount).toInt().coerceIn(0, 255) shl 8) or
            (firstB + (secondB - firstB) * amount).toInt().coerceIn(0, 255)
    }

    private fun rgbDistance(first: Int, second: Int): Double {
        val dr = (first shr 16 and 0xff) - (second shr 16 and 0xff)
        val dg = (first shr 8 and 0xff) - (second shr 8 and 0xff)
        val db = (first and 0xff) - (second and 0xff)
        return kotlin.math.sqrt((dr * dr + dg * dg + db * db).toDouble())
    }

    private fun isArtificiallyDarkened(mixed: Int, first: Int, second: Int): Boolean {
        val mixedDark = (mixed shr 16 and 0xff) < 4 &&
            (mixed shr 8 and 0xff) < 4 && (mixed and 0xff) < 4
        val sourceHasLight = (first shr 16 and 0xff) >= 16 ||
            (first shr 8 and 0xff) >= 16 || (first and 0xff) >= 16 ||
            (second shr 16 and 0xff) >= 16 ||
            (second shr 8 and 0xff) >= 16 || (second and 0xff) >= 16
        return mixedDark && sourceHasLight
    }
}
