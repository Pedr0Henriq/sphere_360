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
        var labels = seamLabels(low, lowW, lowH)
        val gains = exposureGains(low, frames.size)
        val width = 2048
        val height = 1024
        val composed = composeHigh(frames, labels, gains, width, height, lowW, lowH)
        val filtered = filterSeams(composed.pixels, labels, lowW, lowH, width, height)

        val rawBitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        rawBitmap.setPixels(composed.pixels, 0, width, 0, 0, width, height)
        val pdiBitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        pdiBitmap.setPixels(filtered.pixels, 0, width, 0, 0, width, height)
        val rawFile = File(sessionDirectory, "panorama_reference_sem_pdi.jpg")
        val pdiFile = File(sessionDirectory, "panorama_reference_pdi.jpg")
        val finalFile = File(sessionDirectory, "panorama.jpg")
        val blendFile = File(sessionDirectory, "panorama_blend.jpg")
        val maxFile = File(sessionDirectory, "panorama_max.jpg")
        rawFile.outputStream().use { rawBitmap.compress(Bitmap.CompressFormat.JPEG, 90, it) }
        pdiFile.outputStream().use { pdiBitmap.compress(Bitmap.CompressFormat.JPEG, 95, it) }
        rawBitmap.recycle()
        pdiBitmap.recycle()
        val agentSelection = SpherePostProcessingAgent().select(
            sessionDirectory = sessionDirectory,
            finalFile = finalFile,
            candidates = listOf(
                SpherePostProcessingAgent.Candidate("REFERENCE_RAW", rawFile, composed.pixels),
                SpherePostProcessingAgent.Candidate("REFERENCE_PDI", pdiFile, filtered.pixels),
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
            .put("executedComposition", "ICM_COLOR_GRAD_APPROX_PLUS_ADAPTIVE_PDI")
            .put("agentSelectedStrategy", agentSelection.selected.id)
            .put("agentReportPath", agentSelection.reportFile.path)
            .put("algorithmSource", "codigo_algoritmo_sphere360/pipeline_panorama_360_kotlin_referencia.py")
            .put("pdiSource", "codigo_algoritmo_sphere360/filtrar_emendas_panorama.py")
            .put("fallbackUsed", false)
            .put("photosProcessed", frames.size)
            .put("width", width).put("height", height)
            .put("projectedPixelPercent", coverage)
            .put("uncoveredPixelPercent", 100.0 - coverage)
            .put("lowResolution", "${lowW}x${lowH}")
            .put("exposureGains", gains.toList())
            .put("pdiFractionPatched", filtered.fractionPatched)
            .put("pdiMeanAlpha", filtered.meanAlpha)
            .put("pdiMaxAlpha", filtered.maxAlpha)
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
        val pixels = IntArray(width * height)
        val valid = BooleanArray(width * height)
        val score = FloatArray(width * height) { -1f }
        val q = frame.quaternion.conjugate()
        val tanH = kotlin.math.tan(frame.k.fx / frame.k.cx).let { if (it.isFinite()) it else 1.0 }
        val tanV = kotlin.math.tan(frame.k.fy / frame.k.cy).let { if (it.isFinite()) it else 1.0 }
        // K é preferido; os limites acima são equivalentes ao FOV efetivo.
        for (y in 0 until height) for (x in 0 until width) {
            val lon = 2.0 * PI * (x + .5) / width - PI
            val lat = PI / 2 - PI * (y + .5) / height
            val cl = cos(lat)
            val local = q.rotate(cl * cos(lon), cl * sin(lon), sin(lat))
            val depth = -local.z
            if (depth <= 1e-4) continue
            val u = frame.k.cx + frame.k.fx * local.x / depth
            val v = frame.k.cy - frame.k.fy * local.y / depth
            if (u < .5 || v < .5 || u >= bitmap.width - 1.5 || v >= bitmap.height - 1.5) continue
            val index = y * width + x
            pixels[index] = sample(bitmap, u, v)
            valid[index] = true
            val nx = abs((u - frame.k.cx) / max(frame.k.cx, 1.0))
            val ny = abs((v - frame.k.cy) / max(frame.k.cy, 1.0))
            score[index] = sqrt(max(1.0 - nx, 0.0) * max(1.0 - ny, 0.0)).toFloat()
        }
        bitmap.recycle()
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
        val gains = DoubleArray(count) { 1.0 }
        val reference = projected.first()
        for (i in 1 until count) {
            val values = ArrayList<Double>()
            val current = projected[i]
            for (p in reference.pixels.indices step 7) if (reference.valid[p] && current.valid[p]) {
                val a = luminance(reference.pixels[p]).coerceAtLeast(1.0)
                val b = luminance(current.pixels[p]).coerceAtLeast(1.0)
                if (a in 18.0..235.0 && b in 18.0..235.0) values += kotlin.math.ln(a / b)
            }
            if (values.size >= 32) {
                values.sort(); gains[i] = exp(values[values.size / 2]).coerceIn(.72, 1.30)
            }
        }
        val median = gains.sorted()[gains.size / 2]
        for (i in gains.indices) gains[i] = (gains[i] / median).coerceIn(.72, 1.30)
        return gains
    }

    private data class Composed(val pixels: IntArray, val covered: BooleanArray)
    private fun composeHigh(frames: List<Frame>, labels: IntArray, gains: DoubleArray, width: Int, height: Int, lowW: Int, lowH: Int): Composed {
        val out = IntArray(width * height)
        val covered = BooleanArray(width * height)
        for ((i, frame) in frames.withIndex()) {
            val bitmap = loadOrientedBitmap(frame.path)
            val q = frame.quaternion.conjugate()
            for (y in 0 until height) for (x in 0 until width) {
                val lowLabel = labels[(min(lowH - 1, y * lowH / height)) * lowW + min(lowW - 1, x * lowW / width)]
                if (lowLabel != i) continue
                val lon = 2.0 * PI * (x + .5) / width - PI; val lat = PI / 2 - PI * (y + .5) / height; val cl = cos(lat)
                val local = q.rotate(cl * cos(lon), cl * sin(lon), sin(lat)); val depth = -local.z
                if (depth <= 1e-4) continue
                val u = frame.k.cx + frame.k.fx * local.x / depth; val v = frame.k.cy - frame.k.fy * local.y / depth
                if (u < .5 || v < .5 || u >= bitmap.width - 1.5 || v >= bitmap.height - 1.5) continue
                val color = applyGain(sample(bitmap, u, v), gains[i]); out[y * width + x] = color; covered[y * width + x] = true
            }
            bitmap.recycle()
        }
        // Revalidação igual à referência: labels podem perder pixels nas
        // bordas após o upsample. Preenche somente com outra fonte válida.
        for ((i, frame) in frames.withIndex()) {
            if (covered.all { it }) break
            val bitmap = loadOrientedBitmap(frame.path)
            val q = frame.quaternion.conjugate()
            for (y in 0 until height) for (x in 0 until width) {
                val p = y * width + x
                if (covered[p]) continue
                val lon = 2.0 * PI * (x + .5) / width - PI; val lat = PI / 2 - PI * (y + .5) / height; val cl = cos(lat)
                val local = q.rotate(cl * cos(lon), cl * sin(lon), sin(lat)); val depth = -local.z
                if (depth <= 1e-4) continue
                val u = frame.k.cx + frame.k.fx * local.x / depth; val v = frame.k.cy - frame.k.fy * local.y / depth
                if (u < .5 || v < .5 || u >= bitmap.width - 1.5 || v >= bitmap.height - 1.5) continue
                out[p] = applyGain(sample(bitmap, u, v), gains[i]); covered[p] = true
            }
            bitmap.recycle()
        }
        return Composed(out, covered)
    }

    private data class Filtered(val pixels: IntArray, val fractionPatched: Double, val meanAlpha: Double, val maxAlpha: Double)
    private fun filterSeams(pixels: IntArray, labels: IntArray, lowW: Int, lowH: Int, width: Int, height: Int): Filtered {
        val boundary = BooleanArray(lowW * lowH)
        for (y in 0 until lowH) for (x in 0 until lowW) { val p=y*lowW+x; val l=labels[y*lowW+if(x==0)lowW-1 else x-1]; val r=labels[y*lowW+if(x==lowW-1)0 else x+1]; val u=labels[max(0,y-1)*lowW+x]; val d=labels[min(lowH-1,y+1)*lowW+x]; boundary[p]=labels[p]!=l||labels[p]!=r||labels[p]!=u||labels[p]!=d }
        val dist = FloatArray(lowW * lowH) { if (boundary[it]) 0f else 999f }
        repeat(16) { for (y in 0 until lowH) for (x in 0 until lowW) { val p=y*lowW+x; var v=dist[p]; v=min(v,dist[y*lowW+if(x==0)lowW-1 else x-1]+1); v=min(v,dist[y*lowW+if(x==lowW-1)0 else x+1]+1); v=min(v,dist[max(0,y-1)*lowW+x]+1); v=min(v,dist[min(lowH-1,y+1)*lowW+x]+1); dist[p]=v } }
        val ref=width/2048.0; val band=32*ref
        val gray = FloatArray(width * height) { p ->
            val c = pixels[p]
            (.299f * Color.red(c) + .587f * Color.green(c) + .114f * Color.blue(c))
        }
        val lowFrequency = gaussianBlur(gray, width, height, 3.0 * ref)
        val highSquared = FloatArray(gray.size) { p ->
            val high = gray[p] - lowFrequency[p]
            high * high
        }
        val energy = gaussianBlur(highSquared, width, height, 9.0 * ref)
        val blurR = gaussianBlur(FloatArray(gray.size) { Color.red(pixels[it]).toFloat() }, width, height, 10.0 * ref)
        val blurG = gaussianBlur(FloatArray(gray.size) { Color.green(pixels[it]).toFloat() }, width, height, 10.0 * ref)
        val blurB = gaussianBlur(FloatArray(gray.size) { Color.blue(pixels[it]).toFloat() }, width, height, 10.0 * ref)
        val out=pixels.copyOf(); var patched=0; var alphaSum=0.0; var alphaMax=0.0
        for (y in 0 until height) for (x in 0 until width) {
            val p = y * width + x
            val d=dist[min(lowH-1,y*lowH/height)*lowW+min(lowW-1,x*lowW/width)]*width/lowW
            val t=(d/band).coerceIn(0.0,1.0)
            val seamAlpha=1-(t*t*(3-2*t))
            val textureFactor = ((32.0 - sqrt(energy[p].toDouble())) / 32.0)
                .coerceIn(.20, 1.0).let { it.pow(1.1) }
            val alpha=(seamAlpha * textureFactor * .9).coerceIn(0.0,1.0)
            if(alpha>.1)patched++; alphaSum+=alpha; alphaMax=max(alphaMax,alpha)
            if(alpha>0) {
                val c = pixels[p]
                out[p] = Color.rgb(
                    (Color.red(c) * (1-alpha) + blurR[p] * alpha).toInt().coerceIn(0,255),
                    (Color.green(c) * (1-alpha) + blurG[p] * alpha).toInt().coerceIn(0,255),
                    (Color.blue(c) * (1-alpha) + blurB[p] * alpha).toInt().coerceIn(0,255),
                )
            }
        }
        return Filtered(out,patched.toDouble()/(width*height),alphaSum/(width*height),alphaMax)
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
    private fun sample(bitmap: Bitmap, u: Double, v: Double): Int {
        val x = u.toInt(); val y = v.toInt(); val dx = u - x; val dy = v - y
        val a = bitmap.getPixel(x, y); val b = bitmap.getPixel(x + 1, y)
        val c = bitmap.getPixel(x, y + 1); val d = bitmap.getPixel(x + 1, y + 1)
        fun channel(selector: (Int) -> Int): Int {
            val top = selector(a) * (1 - dx) + selector(b) * dx
            val bottom = selector(c) * (1 - dx) + selector(d) * dx
            return (top * (1 - dy) + bottom * dy).toInt().coerceIn(0, 255)
        }
        return Color.rgb(channel(Color::red), channel(Color::green), channel(Color::blue))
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
}
