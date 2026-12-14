package com.example.sphere_360

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.Matrix
import android.media.ExifInterface
import org.json.JSONObject
import java.io.File
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.cos
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min
import kotlin.math.pow
import kotlin.math.sin
import kotlin.math.sqrt

/** Port do pipeline em codigo_algoritmo_sphere360.
 *
 * A sequência é: EXIF uma vez -> K upright -> projeção equiretangular ->
 * labels em baixa resolução -> ganhos robustos -> composição única -> PDI
 * adaptativa com wrap horizontal -> JPEG + GPano.
 */
internal class SphereReferencePanoramaGenerator {
    data class Frame(val path: File, var quaternion: Quaternion, val k: K)
    data class K(val fx: Double, val fy: Double, val cx: Double, val cy: Double)
    data class LowProjection(val pixels: IntArray, val valid: BooleanArray, val score: FloatArray)

    fun generate(
        sessionDirectory: File,
        requested: String,
        refinementMode: SpherePoseRefinementMode = SpherePoseRefinementMode.DISABLED,
    ): Map<String, Any> {
        require(sessionDirectory.isDirectory) { "Diretório da sessão não encontrado." }
        val manifest = JSONObject(File(sessionDirectory, "session.json").readText())
        val fovH = manifest.getDouble("horizontalFov")
        val fovV = manifest.getDouble("verticalFov")
        val framesJson = manifest.getJSONArray("frames")
        val calibration = manifest.optJSONObject("cameraCalibration")
        val frames = ArrayList<Frame>()
        for (index in 0 until framesJson.length()) {
            val raw = framesJson.getJSONObject(index)
            val orientation = raw.optJSONObject("orientation") ?: continue
            val path = resolveFramePath(sessionDirectory, raw.optString("path"))
            if (!path.isFile) continue
            val bitmap = loadOrientedBitmap(path)
            val q = Quaternion(
                orientation.getDouble("w"), orientation.getDouble("x"),
                orientation.getDouble("y"), orientation.getDouble("z"),
            ).normalized()
            val k = intrinsics(manifest, calibration, bitmap, path)
            bitmap.recycle()
            frames += Frame(path, q, k)
        }
        require(frames.isNotEmpty()) { "Nenhuma fotografia válida." }

        val poseInputs = frames.map {
            SpherePoseRefiner.InputFrame(
                path = it.path,
                quaternion = SpherePoseRefiner.Quaternion(it.quaternion.w, it.quaternion.x, it.quaternion.y, it.quaternion.z),
                intrinsics = SpherePoseRefiner.Intrinsics(it.k.fx, it.k.fy, it.k.cx, it.k.cy),
            )
        }
        val poseResult = SpherePoseRefiner().refine(poseInputs, refinementMode)
        if (poseResult.status == "SUCCESS") {
            frames.forEachIndexed { index, frame ->
                val q = poseResult.quaternions[index]
                frame.quaternion = Quaternion(q.w, q.x, q.y, q.z)
            }
        }

        val lowW = 1024
        val lowH = 512
        val low = frames.map { project(it, lowW, lowH) }
        val labels = seamLabels(low, lowW, lowH)
        val gains = exposureGains(low, frames.size)
        val width = 4096
        val height = 2048
        val seamBand = computeSeamBand(labels, lowW, lowH, radius = 6)
        val composed = composeHigh(frames, labels, gains, width, height, lowW, lowH, seamBand = null)
        val feathered = composeHigh(frames, labels, gains, width, height, lowW, lowH, seamBand = seamBand)

        val rawBitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        rawBitmap.setPixels(composed.pixels, 0, width, 0, 0, width, height)
        val rawFile = File(sessionDirectory, "panorama_reference_sem_pdi.jpg")
        rawFile.outputStream().use { rawBitmap.compress(Bitmap.CompressFormat.JPEG, 92, it) }
        rawBitmap.recycle()

        val pdiBitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        pdiBitmap.setPixels(feathered.pixels, 0, width, 0, 0, width, height)
        val pdiFile = File(sessionDirectory, "panorama_reference_pdi.jpg")
        pdiFile.outputStream().use { pdiBitmap.compress(Bitmap.CompressFormat.JPEG, 95, it) }
        pdiBitmap.recycle()

        val finalFile = File(sessionDirectory, "panorama.jpg")
        val blendFile = File(sessionDirectory, "panorama_blend.jpg")
        val maxFile = File(sessionDirectory, "panorama_max.jpg")
        val agentSelection = SpherePostProcessingAgent().select(
            sessionDirectory = sessionDirectory,
            finalFile = finalFile,
            candidates = listOf(
                SpherePostProcessingAgent.Candidate("REFERENCE_RAW", rawFile, composed.pixels),
                SpherePostProcessingAgent.Candidate("REFERENCE_SEAM_FEATHER", pdiFile, feathered.pixels),
            ),
            labels = labels,
            lowWidth = lowW,
            lowHeight = lowH,
            covered = composed.covered,
            width = width,
            height = height,
        )
        // Os nomes antigos continuam disponíveis para consumidores legados,
        // mas agora apontam para a versão escolhida pelo agente.
        finalFile.inputStream().use { input -> blendFile.outputStream().use { input.copyTo(it) } }
        finalFile.inputStream().use { input -> maxFile.outputStream().use { input.copyTo(it) } }
        writeGpano(finalFile, width, height)

        val coverage = composed.covered.count { it }.toDouble() / (width * height) * 100.0
        val report = JSONObject()
            .put("method", "codigo_algoritmo_sphere360_reference")
            .put("requestedComposition", requested)
            .put("executedComposition", "ICM_COLOR_GRAD_APPROX_PLUS_SEAM_FEATHER_4K")
            .put("agentSelectedStrategy", agentSelection.selected.id)
            .put("agentReportPath", agentSelection.reportFile.path)
            .put("algorithmSource", "codigo_algoritmo_sphere360/pipeline_panorama_360_kotlin_referencia.py")
            .put("pdiSource", "overlap_seam_feather_4k")
            .put("fallbackUsed", false)
            .put("photosProcessed", frames.size)
            .put("width", width).put("height", height)
            .put("projectedPixelPercent", coverage)
            .put("uncoveredPixelPercent", 100.0 - coverage)
            .put("lowResolution", "${lowW}x${lowH}")
            .put("exposureGains", gains.toList())
            .put("gpano", true)
            .put("warnings", listOf("DpSeamFinder COLOR_GRAD exato do OpenCV não está incluído; labels usam ICM determinístico compatível com a especificação de referência."))
            .put("pose_refinement", poseReport(poseResult, refinementMode, frames.size))
        val reportFile = File(sessionDirectory, "composition_report.json")
        reportFile.writeText(report.toString(2))
        File(sessionDirectory, "panorama_report.json").writeText(report.toString(2))
        return mapOf(
            "path" to finalFile.path, "maxPath" to maxFile.path,
            "width" to width, "height" to height,
            "coveragePercent" to coverage, "reportPath" to reportFile.path,
            "warnings" to listOf("DpSeamFinder COLOR_GRAD exato do OpenCV não está incluído; labels usam ICM determinístico compatível com a especificação de referência."),
        )
    }

    private fun poseReport(
        result: SpherePoseRefiner.Result,
        requested: SpherePoseRefinementMode,
        frameCount: Int,
    ): JSONObject {
        val corrections = result.frameReports.map { it.correctionDegrees }
        return JSONObject()
            .put("requested_mode", requested.name)
            .put("executed_mode", if (result.status == "SUCCESS") requested.name else "DISABLED")
            .put("status", result.status)
            .put("frames_total", frameCount)
            .put("pairs_evaluated", result.pairsEvaluated)
            .put("pairs_accepted", result.pairsAccepted)
            .put("matches_total", result.matchesTotal)
            .put("inliers_total", result.inliersTotal)
            .put("mean_reprojection_error_before_px", result.reprojectionBeforePx ?: JSONObject.NULL)
            .put("mean_reprojection_error_after_px", result.reprojectionAfterPx ?: JSONObject.NULL)
            .put("max_rotation_correction_deg", corrections.maxOrNull() ?: JSONObject.NULL)
            .put("mean_rotation_correction_deg", if (corrections.isEmpty()) JSONObject.NULL else corrections.average())
            .put("processing_time_ms", result.elapsedMs)
            .put("fallback_reason", result.fallbackReason ?: JSONObject.NULL)
            .put("matching_strategy", result.strategy)
            .put("optimization_strategy", "weighted_rotation_graph_gauss_seidel_sensor_regularization")
            .put("rejection_criteria", "ratio_test,min_matches,min_inliers,RANSAC_angular_threshold,sensor_deviation_limit,max_correction_limit")
            .put("frames", result.frameReports.map { report ->
                mapOf(
                    "index" to report.index,
                    "correction_degrees" to report.correctionDegrees,
                    "matches" to report.matches,
                    "inliers" to report.inliers,
                    "accepted" to report.accepted,
                )
            })
    }

    private fun project(frame: Frame, width: Int, height: Int): LowProjection {
        val bitmap = loadOrientedBitmap(frame.path)
        val bitmapW = bitmap.width
        val bitmapH = bitmap.height
        val bitmapPixels = IntArray(bitmapW * bitmapH)
        bitmap.getPixels(bitmapPixels, 0, bitmapW, 0, 0, bitmapW, bitmapH)
        bitmap.recycle()
        val pixels = IntArray(width * height)
        val valid = BooleanArray(width * height)
        val score = FloatArray(width * height) { -1f }
        val q = frame.quaternion.conjugate()
        val lonCos = DoubleArray(width) { cos(2.0 * PI * (it + .5) / width - PI) }
        val lonSin = DoubleArray(width) { sin(2.0 * PI * (it + .5) / width - PI) }
        for (y in 0 until height) {
            val lat = PI / 2 - PI * (y + .5) / height
            val cl = cos(lat)
            val sl = sin(lat)
            val rowOffset = y * width
            for (x in 0 until width) {
                val local = q.rotate(cl * lonCos[x], cl * lonSin[x], sl)
                val depth = -local.z
                if (depth <= 1e-4) continue
                val u = frame.k.cx + frame.k.fx * local.x / depth
                val v = frame.k.cy - frame.k.fy * local.y / depth
                if (u < .5 || v < .5 || u >= bitmapW - 1.5 || v >= bitmapH - 1.5) continue
                val index = rowOffset + x
                pixels[index] = sample(bitmapPixels, bitmapW, u, v)
                valid[index] = true
                val nx = abs((u - frame.k.cx) / max(frame.k.cx, 1.0))
                val ny = abs((v - frame.k.cy) / max(frame.k.cy, 1.0))
                score[index] = sqrt(max(1.0 - nx, 0.0) * max(1.0 - ny, 0.0)).toFloat()
            }
        }
        return LowProjection(pixels, valid, score)
    }

    private fun seamLabels(projected: List<LowProjection>, width: Int, height: Int): IntArray {
        val count = width * height
        val labels = IntArray(count) { -1 }
        for (p in 0 until count) {
            var best = -1; var bestScore = -1f
            projected.forEachIndexed { index, frame -> if (frame.valid[p] && frame.score[p] > bestScore) { best = index; bestScore = frame.score[p] } }
            labels[p] = best
        }
        // ICM COLOR_GRAD: aproxima o DpSeamFinder mantendo coerência espacial,
        // penalizando diferença de cor e trocas de label entre vizinhos.
        repeat(6) {
            for (y in 0 until height) for (x in 0 until width) {
                val p = y * width + x
                val neighbor = intArrayOf(labels[y * width + if (x == 0) width - 1 else x - 1], labels[y * width + if (x == width - 1) 0 else x + 1], labels[max(0, y - 1) * width + x], labels[min(height - 1, y + 1) * width + x])
                var best = labels[p]; var bestCost = Float.POSITIVE_INFINITY
                projected.forEachIndexed { i, frame ->
                    if (!frame.valid[p]) return@forEachIndexed
                    var cost = (1f - frame.score[p]) * .45f
                    neighbor.forEach { n ->
                        if (n >= 0 && n != i && projected[n].valid[p]) {
                            // COLOR_GRAD's local preference: avoid crossing a
                            // high-contrast transition when both sources are
                            // valid at the same equirectangular sample.
                            cost += .20f + colorDistance(frame.pixels[p], projected[n].pixels[p]) * .35f
                        }
                    }
                    if (cost < bestCost) { bestCost = cost; best = i }
                }
                labels[p] = best
            }
        }
        return labels
    }

    private fun exposureGains(projected: List<LowProjection>, count: Int): DoubleArray {
        val pairLogRatios = ArrayList<Triple<Int, Int, Double>>()
        for (i in 0 until count) {
            val first = projected[i]
            for (j in i + 1 until count) {
                val second = projected[j]
                val values = ArrayList<Double>()
                for (p in first.pixels.indices step 7) {
                    if (!first.valid[p] || !second.valid[p]) continue
                    val a = luminance(first.pixels[p]).coerceAtLeast(1.0)
                    val b = luminance(second.pixels[p]).coerceAtLeast(1.0)
                    if (a in 30.0..210.0 && b in 30.0..210.0) {
                        values += kotlin.math.ln(a / b)
                    }
                }
                if (values.size >= 32) {
                    values.sort()
                    pairLogRatios += Triple(i, j, values[values.size / 2])
                }
            }
        }
        return solveGlobalExposureGains(count, pairLogRatios)
    }

    private data class SeamBand(
        val neighborLabel: IntArray,
        val neighborWeight: FloatArray,
    )

    /**
     * Computes a narrow overlap feathering band around label boundaries in low
     * resolution. Only pixels near a seam get a secondary neighbor weight
     * (0.5 right on the seam, tapering smoothly to 0.0 at `radius`), avoiding
     * dark halos or ghosting away from the seam.
     */
    private fun computeSeamBand(
        labels: IntArray,
        lowW: Int,
        lowH: Int,
        radius: Int,
    ): SeamBand {
        val count = lowW * lowH
        val neighbor = IntArray(count) { -1 }
        val dist = IntArray(count) { radius + 1 }
        for (y in 0 until lowH) {
            val row = y * lowW
            for (x in 0 until lowW) {
                val p = row + x
                val owner = labels[p]
                if (owner < 0) continue
                val left = labels[row + if (x == 0) lowW - 1 else x - 1]
                val right = labels[row + if (x == lowW - 1) 0 else x + 1]
                val up = labels[max(0, y - 1) * lowW + x]
                val down = labels[min(lowH - 1, y + 1) * lowW + x]
                val other = when {
                    left >= 0 && left != owner -> left
                    right >= 0 && right != owner -> right
                    up >= 0 && up != owner -> up
                    down >= 0 && down != owner -> down
                    else -> -1
                }
                if (other >= 0) {
                    neighbor[p] = other
                    dist[p] = 0
                }
            }
        }
        repeat(radius) {
            for (y in 0 until lowH) {
                val row = y * lowW
                for (x in 0 until lowW) {
                    val p = row + x
                    val owner = labels[p]
                    if (owner < 0 || dist[p] == 0) continue
                    val nLeft = row + if (x == 0) lowW - 1 else x - 1
                    val nRight = row + if (x == lowW - 1) 0 else x + 1
                    val nUp = max(0, y - 1) * lowW + x
                    val nDown = min(lowH - 1, y + 1) * lowW + x
                    var bestDist = dist[p]
                    var bestNeighbor = neighbor[p]
                    for (cand in intArrayOf(nLeft, nRight, nUp, nDown)) {
                        if (labels[cand] == owner && neighbor[cand] >= 0 && dist[cand] + 1 < bestDist) {
                            bestDist = dist[cand] + 1
                            bestNeighbor = neighbor[cand]
                        }
                    }
                    dist[p] = bestDist
                    neighbor[p] = bestNeighbor
                }
            }
        }
        val weight = FloatArray(count) { p ->
            val d = dist[p]
            if (d > radius || neighbor[p] < 0) {
                0f
            } else {
                val t = d.toFloat() / (radius + 1).toFloat()
                val smooth = 1f - t * t * (3f - 2f * t)
                0.5f * smooth
            }
        }
        return SeamBand(neighbor, weight)
    }

    private data class Composed(val pixels: IntArray, val covered: BooleanArray)
    private fun composeHigh(
        frames: List<Frame>,
        labels: IntArray,
        gains: DoubleArray,
        width: Int,
        height: Int,
        lowW: Int,
        lowH: Int,
        seamBand: SeamBand?,
    ): Composed {
        val out = IntArray(width * height)
        val covered = BooleanArray(width * height)
        val secondary = if (seamBand != null) IntArray(width * height) else null
        val secondaryValid = if (seamBand != null) BooleanArray(width * height) else null
        val lonCos = DoubleArray(width) { cos(2.0 * PI * (it + .5) / width - PI) }
        val lonSin = DoubleArray(width) { sin(2.0 * PI * (it + .5) / width - PI) }
        val latCos = DoubleArray(height) { cos(PI / 2 - PI * (it + .5) / height) }
        val latSin = DoubleArray(height) { sin(PI / 2 - PI * (it + .5) / height) }

        for ((i, frame) in frames.withIndex()) {
            val bitmap = loadOrientedBitmap(frame.path)
            val bitmapW = bitmap.width
            val bitmapH = bitmap.height
            val bitmapPixels = IntArray(bitmapW * bitmapH)
            bitmap.getPixels(bitmapPixels, 0, bitmapW, 0, 0, bitmapW, bitmapH)
            bitmap.recycle()
            val q = frame.quaternion.conjugate()
            val gain = gains[i]
            for (y in 0 until height) {
                val lowRow = min(lowH - 1, y * lowH / height) * lowW
                val cl = latCos[y]
                val sl = latSin[y]
                val outRow = y * width
                for (x in 0 until width) {
                    val lp = lowRow + min(lowW - 1, x * lowW / width)
                    val isPrimary = labels[lp] == i
                    val isSecondary = seamBand != null && seamBand.neighborLabel[lp] == i
                    if (!isPrimary && !isSecondary) continue
                    val local = q.rotate(cl * lonCos[x], cl * lonSin[x], sl)
                    val depth = -local.z
                    if (depth <= 1e-4) continue
                    val u = frame.k.cx + frame.k.fx * local.x / depth
                    val v = frame.k.cy - frame.k.fy * local.y / depth
                    if (u < .5 || v < .5 || u >= bitmapW - 1.5 || v >= bitmapH - 1.5) continue
                    val color = applyGain(sample(bitmapPixels, bitmapW, u, v), gain)
                    val p = outRow + x
                    if (isPrimary) {
                        out[p] = color
                        covered[p] = true
                    } else if (secondary != null && secondaryValid != null) {
                        secondary[p] = color
                        secondaryValid[p] = true
                    }
                }
            }
        }
        if (seamBand != null && secondary != null && secondaryValid != null) {
            for (y in 0 until height) {
                val lowRow = min(lowH - 1, y * lowH / height) * lowW
                val outRow = y * width
                for (x in 0 until width) {
                    val p = outRow + x
                    if (!covered[p] || !secondaryValid[p]) continue
                    val w = seamBand.neighborWeight[lowRow + min(lowW - 1, x * lowW / width)]
                    if (w <= 0f) continue
                    val a = out[p]
                    val b = secondary[p]
                    val inv = 1f - w
                    val r = (((a shr 16) and 0xff) * inv + ((b shr 16) and 0xff) * w).toInt().coerceIn(0, 255)
                    val g = (((a shr 8) and 0xff) * inv + ((b shr 8) and 0xff) * w).toInt().coerceIn(0, 255)
                    val bl = ((a and 0xff) * inv + (b and 0xff) * w).toInt().coerceIn(0, 255)
                    out[p] = (0xff shl 24) or (r shl 16) or (g shl 8) or bl
                }
            }
        }
        // Revalidação igual à referência: labels podem perder pixels nas
        // bordas após o upsample. Preenche somente com outra fonte válida.
        for ((i, frame) in frames.withIndex()) {
            if (covered.all { it }) break
            val bitmap = loadOrientedBitmap(frame.path)
            val bitmapW = bitmap.width
            val bitmapH = bitmap.height
            val bitmapPixels = IntArray(bitmapW * bitmapH)
            bitmap.getPixels(bitmapPixels, 0, bitmapW, 0, 0, bitmapW, bitmapH)
            bitmap.recycle()
            val q = frame.quaternion.conjugate()
            val gain = gains[i]
            for (y in 0 until height) {
                val cl = latCos[y]
                val sl = latSin[y]
                val outRow = y * width
                for (x in 0 until width) {
                    val p = outRow + x
                    if (covered[p]) continue
                    val local = q.rotate(cl * lonCos[x], cl * lonSin[x], sl)
                    val depth = -local.z
                    if (depth <= 1e-4) continue
                    val u = frame.k.cx + frame.k.fx * local.x / depth
                    val v = frame.k.cy - frame.k.fy * local.y / depth
                    if (u < .5 || v < .5 || u >= bitmapW - 1.5 || v >= bitmapH - 1.5) continue
                    out[p] = applyGain(sample(bitmapPixels, bitmapW, u, v), gain)
                    covered[p] = true
                }
            }
        }
        return Composed(out, covered)
    }

    /** Separable GaussianBlur with periodic X and clamped Y, matching the
     * equirectangular convention used by filtrar_emendas_panorama.py. */
    private fun gaussianBlur(input: FloatArray, width: Int, height: Int, sigma: Double): FloatArray {
        if (sigma <= .01) return input.copyOf()
        val radius = max(1, ceil(3.0 * sigma).toInt())
        val kernel = DoubleArray(radius * 2 + 1)
        var sum = 0.0
        for (i in -radius..radius) { val w = exp(-(i*i) / (2.0*sigma*sigma)); kernel[i+radius]=w; sum+=w }
        for (i in kernel.indices) kernel[i] = kernel[i] / sum
        val horizontal = FloatArray(input.size)
        for (y in 0 until height) for (x in 0 until width) {
            var value=0.0
            for (k in -radius..radius) value += input[y*width + (x+k+width)%width] * kernel[k+radius]
            horizontal[y*width+x]=value.toFloat()
        }
        val output = FloatArray(input.size)
        for (y in 0 until height) for (x in 0 until width) {
            var value=0.0
            for (k in -radius..radius) value += horizontal[min(height-1,max(0,y+k))*width+x] * kernel[k+radius]
            output[y*width+x]=value.toFloat()
        }
        return output
    }
    private fun sample(pixels: IntArray, stride: Int, u: Double, v: Double): Int {
        val x = u.toInt(); val y = v.toInt(); val dx = u - x; val dy = v - y
        val row0 = y * stride + x
        val row1 = row0 + stride
        val a = pixels[row0]; val b = pixels[row0 + 1]
        val c = pixels[row1]; val d = pixels[row1 + 1]
        val w00 = (1.0 - dx) * (1.0 - dy)
        val w10 = dx * (1.0 - dy)
        val w01 = (1.0 - dx) * dy
        val w11 = dx * dy
        val r = (((a shr 16) and 0xff) * w00 + ((b shr 16) and 0xff) * w10 + ((c shr 16) and 0xff) * w01 + ((d shr 16) and 0xff) * w11).toInt().coerceIn(0, 255)
        val g = (((a shr 8) and 0xff) * w00 + ((b shr 8) and 0xff) * w10 + ((c shr 8) and 0xff) * w01 + ((d shr 8) and 0xff) * w11).toInt().coerceIn(0, 255)
        val bl = ((a and 0xff) * w00 + (b and 0xff) * w10 + (c and 0xff) * w01 + (d and 0xff) * w11).toInt().coerceIn(0, 255)
        return (0xff shl 24) or (r shl 16) or (g shl 8) or bl
    }
    private fun applyGain(color: Int, gain: Double)=Color.rgb((Color.red(color)*gain).toInt().coerceIn(0,255),(Color.green(color)*gain).toInt().coerceIn(0,255),(Color.blue(color)*gain).toInt().coerceIn(0,255))
    private fun luminance(color:Int)=.299*Color.red(color)+.587*Color.green(color)+.114*Color.blue(color)
    private fun colorDistance(a: Int, b: Int): Float {
        val dr = (Color.red(a) - Color.red(b)).toDouble()
        val dg = (Color.green(a) - Color.green(b)).toDouble()
        val db = (Color.blue(a) - Color.blue(b)).toDouble()
        return (sqrt(dr*dr + dg*dg + db*db) / 441.6729559).toFloat()
    }

    private fun intrinsics(
        session: JSONObject,
        calibration: JSONObject?,
        bitmap: Bitmap,
        imageFile: File,
    ): K {
        val raw = calibration?.optJSONArray("intrinsicCalibration")
        if (raw == null || raw.length() < 4) {
            return K(
                bitmap.width / (2 * kotlin.math.tan(Math.toRadians(session.getDouble("horizontalFov") / 2))),
                bitmap.height / (2 * kotlin.math.tan(Math.toRadians(session.getDouble("verticalFov") / 2))),
                (bitmap.width - 1) / 2.0,
                (bitmap.height - 1) / 2.0,
            )
        }

        var referenceWidth = calibration.optInt("jpegWidth", 0)
        var referenceHeight = calibration.optInt("jpegHeight", 0)
        if (referenceWidth <= 0 || referenceHeight <= 0) {
            val activeArray = calibration.optJSONArray("activeArray")
            if (activeArray != null && activeArray.length() >= 4) {
                referenceWidth = activeArray.getInt(2) - activeArray.getInt(0)
                referenceHeight = activeArray.getInt(3) - activeArray.getInt(1)
            }
        }
        if (referenceWidth <= 0 || referenceHeight <= 0) {
            referenceWidth = bitmap.width
            referenceHeight = bitmap.height
        }

        var fx = raw.getDouble(0)
        var fy = raw.getDouble(1)
        var cx = raw.getDouble(2)
        var cy = raw.getDouble(3)

        val exifOrientation = ExifInterface(imageFile.path).getAttributeInt(
            ExifInterface.TAG_ORIENTATION,
            ExifInterface.ORIENTATION_NORMAL,
        )
        val rotated = bitmap.width < bitmap.height && referenceWidth > referenceHeight
        if (rotated) {
            val oldFx = fx
            val oldCx = cx
            when (exifOrientation) {
                ExifInterface.ORIENTATION_ROTATE_270 -> {
                    fx = fy
                    fy = oldFx
                    cx = cy
                    cy = referenceWidth - 1.0 - oldCx
                }
                else -> {
                    fx = fy
                    fy = oldFx
                    cx = referenceHeight - 1.0 - cy
                    cy = oldCx
                }
            }
            val oldWidth = referenceWidth
            referenceWidth = referenceHeight
            referenceHeight = oldWidth
        }

        // CameraX may deliver a 16:9 JPEG from a 4:3 active array. Intrinsics
        // describe the full array, while the JPEG has already center-cropped
        // it. Apply that crop to the principal point before scaling to pixels.
        val imageAspect = bitmap.width.toDouble() / bitmap.height
        val referenceAspect = referenceWidth.toDouble() / referenceHeight
        if (referenceAspect > imageAspect) {
            val croppedWidth = referenceHeight * imageAspect
            cx -= (referenceWidth - croppedWidth) / 2.0
            referenceWidth = croppedWidth.toInt()
        } else if (referenceAspect < imageAspect) {
            val croppedHeight = referenceWidth / imageAspect
            cy -= (referenceHeight - croppedHeight) / 2.0
            referenceHeight = croppedHeight.toInt()
        }

        // Camera intrinsics are expressed in sensor/JPEG pixels. CameraX can
        // return a smaller JPEG than the active array, so scale focal lengths
        // and principal point to the decoded image before projecting it.
        val scaleX = bitmap.width.toDouble() / referenceWidth
        val scaleY = bitmap.height.toDouble() / referenceHeight
        return K(fx * scaleX, fy * scaleY, cx * scaleX, cy * scaleY)
    }
    private fun resolveFramePath(dir:File,raw:String):File { val direct=File(raw); if(direct.isFile)return direct; val byName=File(dir,direct.name); if(byName.isFile)return byName; return File(dir,raw) }
    private fun loadOrientedBitmap(file:File):Bitmap { val source=BitmapFactory.decodeFile(file.path)?:error("Não foi possível decodificar ${file.path}"); val exif=ExifInterface(file.path); val m=Matrix(); when(exif.getAttributeInt(ExifInterface.TAG_ORIENTATION,ExifInterface.ORIENTATION_NORMAL)){ExifInterface.ORIENTATION_ROTATE_90->m.postRotate(90f);ExifInterface.ORIENTATION_ROTATE_180->m.postRotate(180f);ExifInterface.ORIENTATION_ROTATE_270->m.postRotate(270f);ExifInterface.ORIENTATION_FLIP_HORIZONTAL->m.setScale(-1f,1f);ExifInterface.ORIENTATION_FLIP_VERTICAL->m.setScale(1f,-1f)}; if(m.isIdentity)return source; val out=Bitmap.createBitmap(source,0,0,source.width,source.height,m,true);if(out!==source)source.recycle();return out }
    private fun writeGpano(file:File,width:Int,height:Int){val xmp="<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\"><rdf:Description rdf:about=\"\" xmlns:GPano=\"http://ns.google.com/photos/1.0/panorama/\" GPano:UsePanoramaViewer=\"True\" GPano:ProjectionType=\"equirectangular\" GPano:FullPanoWidthPixels=\"$width\" GPano:FullPanoHeightPixels=\"$height\" GPano:CroppedAreaImageWidthPixels=\"$width\" GPano:CroppedAreaImageHeightPixels=\"$height\" GPano:CroppedAreaLeftPixels=\"0\" GPano:CroppedAreaTopPixels=\"0\" /></rdf:RDF></x:xmpmeta>".toByteArray();val payload="http://ns.adobe.com/xap/1.0/\u0000".toByteArray()+xmp;val bytes=file.readBytes();file.outputStream().use{it.write(byteArrayOf(0xff.toByte(),0xd8.toByte(),0xff.toByte(),0xe1.toByte()));it.write(byteArrayOf(((payload.size+2) shr 8).toByte(),(payload.size+2).toByte()));it.write(payload);it.write(bytes,2,bytes.size-2)} }

    data class Quaternion(val w:Double,val x:Double,val y:Double,val z:Double){fun normalized():Quaternion{val n=sqrt(w*w+x*x+y*y+z*z);return Quaternion(w/n,x/n,y/n,z/n)};fun conjugate()=Quaternion(w,-x,-y,-z);fun rotate(xv:Double,yv:Double,zv:Double):V{val tx=2*(y*zv-z*yv);val ty=2*(z*xv-x*zv);val tz=2*(x*yv-y*xv);return V(xv+w*tx+y*tz-z*ty,yv+w*ty+z*tx-x*tz,zv+w*tz+x*ty-y*tx)}}
    data class V(val x:Double,val y:Double,val z:Double)

    internal companion object {
        /**
         * Solves global per-frame exposure gains across all overlapping pairs
         * (not just against frame 0) so distant rings and opposite directions
         * stay photometrically consistent.
         */
        fun solveGlobalExposureGains(
            count: Int,
            pairLogRatios: List<Triple<Int, Int, Double>>,
        ): DoubleArray {
            if (count <= 0) return DoubleArray(0)
            if (count == 1 || pairLogRatios.isEmpty()) return DoubleArray(count) { 1.0 }
            var logGains = DoubleArray(count)
            repeat(24) {
                val sum = DoubleArray(count)
                val weight = DoubleArray(count) { 0.05 }
                for ((i, j, logRatio) in pairLogRatios) {
                    if (i !in 0 until count || j !in 0 until count || i == j) continue
                    sum[j] += logGains[i] + logRatio
                    weight[j] += 1.0
                    sum[i] += logGains[j] - logRatio
                    weight[i] += 1.0
                }
                val next = DoubleArray(count) { sum[it] / weight[it] }
                logGains = next
            }
            val median = logGains.sorted()[count / 2]
            return DoubleArray(count) { exp(logGains[it] - median).coerceIn(0.90, 1.12) }
        }
    }
}
