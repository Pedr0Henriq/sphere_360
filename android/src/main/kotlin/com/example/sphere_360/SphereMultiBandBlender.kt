package com.example.sphere_360

import kotlin.math.max
import kotlin.math.min

/**
 * Multi-Band Blending baseado na pirâmide Laplaciana de Burt & Adelson (1983)
 * e Brown & Lowe (2007), operando em espaço linear com periodicidade horizontal
 * (wrap 0°/360°) para panoramas equiretangulares.
 *
 * Para manter o consumo de memória baixo em Android (4K = 4096x2048), as bandas
 * de média/baixa frequência (níveis 1..4: 2048x1024 até 256x128) são acumuladas
 * frame a frame via pirâmide Laplaciana exata, e recombinadas com a banda de
 * alta frequência (nível 0 em 4K) do mapa de emendas, evitando manchas de brilho
 * em tetos/paredes lisas sem introduzir ghosting em detalhes finos.
 */
internal class SphereMultiBandBlender(
    val width: Int,
    val height: Int,
    levels: Int = 4,
) {
    private val numLevels: Int = levels.coerceIn(2, 5)
    private val widths = IntArray(numLevels)
    private val heights = IntArray(numLevels)
    private val accumR: Array<FloatArray>
    private val accumG: Array<FloatArray>
    private val accumB: Array<FloatArray>
    private val accumW: Array<FloatArray>

    init {
        var w = width
        var h = height
        for (l in 0 until numLevels) {
            widths[l] = max(2, w)
            heights[l] = max(2, h)
            w = max(2, w / 2)
            h = max(2, h / 2)
        }
        accumR = Array(numLevels) { FloatArray(widths[it] * heights[it]) }
        accumG = Array(numLevels) { FloatArray(widths[it] * heights[it]) }
        accumB = Array(numLevels) { FloatArray(widths[it] * heights[it]) }
        accumW = Array(numLevels) { FloatArray(widths[it] * heights[it]) }
    }

    /**
     * Acumula uma imagem projetada em espaço linear [0..1] (com máscara de
     * validade e peso do seam finder) na pirâmide Laplaciana global.
     */
    fun feed(
        linearR: FloatArray,
        linearG: FloatArray,
        linearB: FloatArray,
        valid: BooleanArray,
        seamWeight: FloatArray,
    ) {
        val gR = arrayOfNulls<FloatArray>(numLevels)
        val gG = arrayOfNulls<FloatArray>(numLevels)
        val gB = arrayOfNulls<FloatArray>(numLevels)
        val gV = arrayOfNulls<FloatArray>(numLevels)
        val gW = arrayOfNulls<FloatArray>(numLevels)

        val n0 = widths[0] * heights[0]
        val v0 = FloatArray(n0) { if (valid[it]) 1f else 0f }
        // Pré-multiplica pela máscara de validade para evitar vazamento de preto
        // das regiões fora da foto durante o downsample gaussiano.
        gR[0] = FloatArray(n0) { if (valid[it]) linearR[it] else 0f }
        gG[0] = FloatArray(n0) { if (valid[it]) linearG[it] else 0f }
        gB[0] = FloatArray(n0) { if (valid[it]) linearB[it] else 0f }
        gV[0] = v0
        gW[0] = seamWeight.copyOf()

        for (l in 0 until numLevels - 1) {
            val sw = widths[l]
            val sh = heights[l]
            val dw = widths[l + 1]
            val dh = heights[l + 1]
            gV[l + 1] = downsample(gV[l]!!, sw, sh, dw, dh)
            gR[l + 1] = downsample(gR[l]!!, sw, sh, dw, dh)
            gG[l + 1] = downsample(gG[l]!!, sw, sh, dw, dh)
            gB[l + 1] = downsample(gB[l]!!, sw, sh, dw, dh)
            gW[l + 1] = downsample(gW[l]!!, sw, sh, dw, dh)
        }

        // Mantém gR/gG/gB pré-multiplicados por gV em todos os níveis para
        // aplicar Normalized Convolution (Knutsson & Westin, 1993) no upsample:
        // dividir upsample(gR[l+1]) por upsample(gV[l+1]) elimina o vazamento
        // de preto (halos artificiais) na fronteira válida de cada foto.
        for (l in 0 until numLevels) {
            val w = widths[l]
            val h = heights[l]
            val rPre = gR[l]!!
            val gPre = gG[l]!!
            val bPre = gB[l]!!
            val v = gV[l]!!
            val mask = gW[l]!!
            val accR = accumR[l]
            val accG = accumG[l]
            val accB = accumB[l]
            val accW = accumW[l]

            if (l < numLevels - 1) {
                val upRPre = upsample(gR[l + 1]!!, widths[l + 1], heights[l + 1], w, h)
                val upGPre = upsample(gG[l + 1]!!, widths[l + 1], heights[l + 1], w, h)
                val upBPre = upsample(gB[l + 1]!!, widths[l + 1], heights[l + 1], w, h)
                val upV = upsample(gV[l + 1]!!, widths[l + 1], heights[l + 1], w, h)
                for (i in mask.indices) {
                    val vi = v[i]
                    if (vi <= 1e-4f) continue
                    val wt = mask[i]
                    if (wt <= 1e-6f) continue
                    val invV = 1f / vi
                    val curR = rPre[i] * invV
                    val curG = gPre[i] * invV
                    val curB = bPre[i] * invV
                    val uvi = upV[i]
                    val upR = if (uvi > 1e-4f) upRPre[i] / uvi else curR
                    val upG = if (uvi > 1e-4f) upGPre[i] / uvi else curG
                    val upB = if (uvi > 1e-4f) upBPre[i] / uvi else curB
                    accR[i] += (curR - upR) * wt
                    accG[i] += (curG - upG) * wt
                    accB[i] += (curB - upB) * wt
                    accW[i] += wt
                }
            } else {
                for (i in mask.indices) {
                    val vi = v[i]
                    if (vi <= 1e-4f) continue
                    val wt = mask[i]
                    if (wt <= 1e-6f) continue
                    val invV = 1f / vi
                    accR[i] += (rPre[i] * invV) * wt
                    accG[i] += (gPre[i] * invV) * wt
                    accB[i] += (bPre[i] * invV) * wt
                    accW[i] += wt
                }
            }
        }
    }

    /**
     * Reconstrói a imagem linear final (R, G, B) colapsando a pirâmide do nível
     * mais grosseiro até o nível 0.
     */
    fun blend(): Triple<FloatArray, FloatArray, FloatArray> {
        var curR = normalizeBand(accumR[numLevels - 1], accumW[numLevels - 1])
        var curG = normalizeBand(accumG[numLevels - 1], accumW[numLevels - 1])
        var curB = normalizeBand(accumB[numLevels - 1], accumW[numLevels - 1])

        for (l in numLevels - 2 downTo 0) {
            val w = widths[l]
            val h = heights[l]
            val upR = upsample(curR, widths[l + 1], heights[l + 1], w, h)
            val upG = upsample(curG, widths[l + 1], heights[l + 1], w, h)
            val upB = upsample(curB, widths[l + 1], heights[l + 1], w, h)
            val lapR = normalizeBand(accumR[l], accumW[l])
            val lapG = normalizeBand(accumG[l], accumW[l])
            val lapB = normalizeBand(accumB[l], accumW[l])
            val n = w * h
            val nextR = FloatArray(n) { (upR[it] + lapR[it]).coerceIn(0f, 1f) }
            val nextG = FloatArray(n) { (upG[it] + lapG[it]).coerceIn(0f, 1f) }
            val nextB = FloatArray(n) { (upB[it] + lapB[it]).coerceIn(0f, 1f) }
            curR = nextR
            curG = nextG
            curB = nextB
        }
        return Triple(curR, curG, curB)
    }

    companion object {
        private fun normalizeBand(sum: FloatArray, weight: FloatArray): FloatArray =
            FloatArray(sum.size) { i ->
                val w = weight[i]
                if (w > 1e-6f) sum[i] / w else 0f
            }

        /** Downsample 2x com filtro binomial separável [1, 4, 6, 4, 1]/16 e wrap horizontal. */
        fun downsample(src: FloatArray, sw: Int, sh: Int, dw: Int, dh: Int): FloatArray {
            val tmp = FloatArray(dw * sh)
            for (y in 0 until sh) {
                val sRow = y * sw
                val dRow = y * dw
                for (dx in 0 until dw) {
                    val sx = dx * 2
                    val xM2 = (sx - 2 + sw) % sw
                    val xM1 = (sx - 1 + sw) % sw
                    val x0 = sx % sw
                    val xP1 = (sx + 1) % sw
                    val xP2 = (sx + 2) % sw
                    tmp[dRow + dx] = (
                        src[sRow + xM2] +
                            4f * src[sRow + xM1] +
                            6f * src[sRow + x0] +
                            4f * src[sRow + xP1] +
                            src[sRow + xP2]
                        ) * 0.0625f
                }
            }
            val dst = FloatArray(dw * dh)
            for (dy in 0 until dh) {
                val sy = dy * 2
                val yM2 = (sy - 2).coerceIn(0, sh - 1) * dw
                val yM1 = (sy - 1).coerceIn(0, sh - 1) * dw
                val y0 = sy.coerceIn(0, sh - 1) * dw
                val yP1 = (sy + 1).coerceIn(0, sh - 1) * dw
                val yP2 = (sy + 2).coerceIn(0, sh - 1) * dw
                val dRow = dy * dw
                for (dx in 0 until dw) {
                    dst[dRow + dx] = (
                        tmp[yM2 + dx] +
                            4f * tmp[yM1 + dx] +
                            6f * tmp[y0 + dx] +
                            4f * tmp[yP1 + dx] +
                            tmp[yP2 + dx]
                        ) * 0.0625f
                }
            }
            return dst
        }

        /** Upsample bilinear com wrap horizontal (0°/360°) e clamp vertical. */
        fun upsample(src: FloatArray, sw: Int, sh: Int, dw: Int, dh: Int): FloatArray {
            val dst = FloatArray(dw * dh)
            val scaleX = sw.toFloat() / dw.toFloat()
            val scaleY = sh.toFloat() / dh.toFloat()
            for (dy in 0 until dh) {
                val fy = ((dy + 0.5f) * scaleY - 0.5f).coerceIn(0f, (sh - 1).toFloat())
                val y0 = fy.toInt()
                val y1 = min(sh - 1, y0 + 1)
                val wy = fy - y0
                val row0 = y0 * sw
                val row1 = y1 * sw
                val dRow = dy * dw
                for (dx in 0 until dw) {
                    var fx = (dx + 0.5f) * scaleX - 0.5f
                    if (fx < 0f) fx += sw
                    val x0 = fx.toInt() % sw
                    val x1 = (x0 + 1) % sw
                    val wx = fx - fx.toInt()
                    val v00 = src[row0 + x0]
                    val v10 = src[row0 + x1]
                    val v01 = src[row1 + x0]
                    val v11 = src[row1 + x1]
                    val top = v00 + (v10 - v00) * wx
                    val bot = v01 + (v11 - v01) * wx
                    dst[dRow + dx] = top + (bot - top) * wy
                }
            }
            return dst
        }

        /**
         * Preenche micro-buracos isolados (ex.: triângulos de vértice entre 3
         * frames na ultrawide) fora da região do nadir por difusão iterativa a
         * partir da borda válida, preservando o wrap horizontal 360°.
         * Não modifica o array `covered` original para manter métricas honestas.
         */
        fun fillMicroHoles(
            pixels: IntArray,
            covered: BooleanArray,
            width: Int,
            height: Int,
            maxRadius: Int = 28,
            nadirCutoffFraction: Double = 0.85,
        ): Int {
            val maxY = (height * nadirCutoffFraction).toInt().coerceIn(0, height)
            val filled = covered.copyOf()
            var totalFilled = 0
            val nextFilled = BooleanArray(pixels.size)
            val nextPixels = IntArray(pixels.size)

            for (step in 0 until maxRadius) {
                var changed = 0
                for (y in 0 until maxY) {
                    val row = y * width
                    val upRow = max(0, y - 1) * width
                    val downRow = min(height - 1, y + 1) * width
                    for (x in 0 until width) {
                        val p = row + x
                        if (filled[p]) continue
                        val xl = row + if (x == 0) width - 1 else x - 1
                        val xr = row + if (x == width - 1) 0 else x + 1
                        val yu = upRow + x
                        val yd = downRow + x
                        var rSum = 0; var gSum = 0; var bSum = 0; var cnt = 0
                        for (nb in intArrayOf(xl, xr, yu, yd)) {
                            if (filled[nb]) {
                                val c = pixels[nb]
                                rSum += (c shr 16) and 0xff
                                gSum += (c shr 8) and 0xff
                                bSum += c and 0xff
                                cnt++
                            }
                        }
                        if (cnt > 0) {
                            nextFilled[p] = true
                            nextPixels[p] = (0xff shl 24) or ((rSum / cnt) shl 16) or ((gSum / cnt) shl 8) or (bSum / cnt)
                            changed++
                        }
                    }
                }
                if (changed == 0) break
                for (y in 0 until maxY) {
                    val row = y * width
                    for (x in 0 until width) {
                        val p = row + x
                        if (nextFilled[p]) {
                            filled[p] = true
                            pixels[p] = nextPixels[p]
                            nextFilled[p] = false
                            totalFilled++
                        }
                    }
                }
            }
            return totalFilled
        }
    }
}
