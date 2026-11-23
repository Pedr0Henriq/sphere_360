package com.example.sphere_360

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.acos
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.sin
import kotlin.math.sqrt

/**
 * Validação visual leve e conservadora, sem OpenCV.
 *
 * A geometria seleciona direções compartilhadas usando os quaternions reais;
 * a evidência visual é uma correlação de luminância em resolução reduzida.
 * Isso não estima pose nem substitui ORB/SIFT: baixa textura e baixa evidência
 * retornam inconclusive.
 */
internal class CaptureVisualValidation {
    private val executor: ExecutorService = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    fun validate(call: io.flutter.plugin.common.MethodCall, result: MethodChannel.Result) {
        val args = call.arguments as? Map<*, *>
        val directory = args?.get("sessionDirectory") as? String
        val currentId = args?.get("frameId") as? String
        val rawFrames = args?.get("frames") as? List<*>
        val horizontalFov = (args?.get("horizontalFov") as? Number)?.toDouble()
        val verticalFov = (args?.get("verticalFov") as? Number)?.toDouble()
        if (directory.isNullOrBlank() || currentId.isNullOrBlank() ||
            rawFrames == null || horizontalFov == null || verticalFov == null) {
            result.error("INVALID_VALIDATION", "Dados insuficientes para validação visual.", null)
            return
        }
        executor.execute {
            try {
                val output = validateInternal(
                    File(directory), currentId, rawFrames, horizontalFov, verticalFov,
                )
                mainHandler.post { result.success(output) }
            } catch (error: Throwable) {
                mainHandler.post {
                    result.error("VISUAL_VALIDATION_ERROR", error.message, null)
                }
            }
        }
    }

    fun dispose() = executor.shutdownNow()

    private fun validateInternal(
        directory: File,
        currentId: String,
        rawFrames: List<*>,
        horizontalFov: Double,
        verticalFov: Double,
    ): Map<String, Any> {
        val started = System.nanoTime()
        val frames = rawFrames.mapNotNull { raw ->
            val map = raw as? Map<*, *> ?: return@mapNotNull null
            val orientation = map["orientation"] as? Map<*, *> ?: return@mapNotNull null
            val pathValue = map["path"] as? String ?: return@mapNotNull null
            val path = File(pathValue).let { if (it.isAbsolute) it else File(directory, pathValue) }
            Frame(
                id = map["frameId"] as? String ?: path.nameWithoutExtension,
                path = path,
                quaternion = Quaternion(
                    (orientation["w"] as? Number)?.toDouble() ?: return@mapNotNull null,
                    (orientation["x"] as? Number)?.toDouble() ?: return@mapNotNull null,
                    (orientation["y"] as? Number)?.toDouble() ?: return@mapNotNull null,
                    (orientation["z"] as? Number)?.toDouble() ?: return@mapNotNull null,
                ).normalized(),
            )
        }
        val current = frames.firstOrNull { it.id == currentId }
            ?: error("Frame atual não encontrado: $currentId")
        val currentBitmap = decode(current.path) ?: error("Imagem atual indisponível.")
        val pairs = JSONArray()
        for (other in frames) {
            if (other.id == current.id) continue
            val overlap = sharedDirections(current.quaternion, other.quaternion, horizontalFov, verticalFov)
            if (overlap < MIN_OVERLAP) continue
            val otherBitmap = decode(other.path) ?: continue
            val visual = compare(current, other, currentBitmap, otherBitmap, horizontalFov, verticalFov)
            otherBitmap.recycle()
            pairs.put(JSONObject().apply {
                put("frameId", other.id)
                put("predictedOverlap", overlap)
                put("matches", visual.samples)
                put("consistentSamples", visual.consistent)
                put("correlation", visual.correlation)
                put("medianLumaError", visual.error)
                put("status", visual.status)
                put("reason", visual.reason)
            })
        }
        currentBitmap.recycle()
        val pairMaps = (0 until pairs.length()).map { index ->
            val pair = pairs.getJSONObject(index)
            mapOf<String, Any>(
                "frameId" to pair.optString("frameId"),
                "predictedOverlap" to pair.optDouble("predictedOverlap", 0.0),
                "matches" to pair.optInt("matches", 0),
                "consistentSamples" to pair.optInt("consistentSamples", 0),
                "correlation" to pair.optDouble("correlation", 0.0),
                "medianLumaError" to pair.optDouble("medianLumaError", 1.0),
                "status" to pair.optString("status", "inconclusive"),
                "reason" to pair.optString("reason", "unknown"),
            )
        }
        val statuses = pairMaps.map { it["status"] as String }
        val status = when {
            statuses.any { it == "potential_misalignment" } -> "potential_misalignment"
            statuses.any { it == "compatible" } -> "compatible"
            else -> "inconclusive"
        }
        val reason = when (status) {
            "compatible" -> "Ao menos um vizinho apresentou evidência visual consistente."
            "potential_misalignment" -> "Há sobreposição prevista com baixa consistência visual; isso não prova deslocamento físico."
            else -> "Não houve evidência visual suficiente ou os vizinhos têm baixa textura."
        }
        val output = mapOf(
            "version" to 1,
            "frameId" to currentId,
            "status" to status,
            "reason" to reason,
            "pairs" to pairMaps,
            "elapsedMilliseconds" to ((System.nanoTime() - started) / 1_000_000L).toInt(),
        )
        val currentJson = JSONObject(output).apply {
            put("horizontalFov", horizontalFov)
            put("verticalFov", verticalFov)
            put("algorithm", "geometric_overlap_luma_correlation")
        }
        val reportFile = File(directory, "capture_validation.json")
        val document = if (reportFile.isFile) {
            runCatching { JSONObject(reportFile.readText()) }.getOrElse { JSONObject() }
        } else {
            JSONObject()
        }
        val reports = document.optJSONArray("reports") ?: JSONArray()
        reports.put(currentJson)
        document.put("version", 1)
        document.put("algorithm", "geometric_overlap_luma_correlation")
        document.put("reports", reports)
        reportFile.writeText(document.toString(2))
        return output
    }

    private fun decode(path: File): Bitmap? {
        if (!path.isFile) return null
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(path.path, bounds)
        val scale = max(1, max(bounds.outWidth, bounds.outHeight) / 512)
        return BitmapFactory.decodeFile(path.path, BitmapFactory.Options().apply {
            inSampleSize = scale
            inPreferredConfig = Bitmap.Config.RGB_565
        })
    }

    private fun compare(
        first: Frame,
        second: Frame,
        firstBitmap: Bitmap,
        secondBitmap: Bitmap,
        horizontalFov: Double,
        verticalFov: Double,
    ): VisualResult {
        val valuesA = ArrayList<Double>()
        val valuesB = ArrayList<Double>()
        val tanH = kotlin.math.tan(Math.toRadians(horizontalFov / 2.0))
        val tanV = kotlin.math.tan(Math.toRadians(verticalFov / 2.0))
        for (row in 0 until GRID_V) for (column in 0 until GRID_H) {
            val lon = 2.0 * PI * (column.toDouble() / GRID_H - 0.5)
            val lat = PI * (0.5 - row.toDouble() / GRID_V)
            val direction = Vec(cos(lat) * sin(lon), cos(lat) * cos(lon), sin(lat))
            val a = project(first.quaternion.conjugate().rotate(direction), firstBitmap, tanH, tanV)
            val b = project(second.quaternion.conjugate().rotate(direction), secondBitmap, tanH, tanV)
            if (a == null || b == null) continue
            valuesA += luma(firstBitmap.getPixel(a.first, a.second))
            valuesB += luma(secondBitmap.getPixel(b.first, b.second))
        }
        if (valuesA.size < MIN_SAMPLES) return VisualResult("inconclusive", valuesA.size, 0, 0.0, 1.0, "insufficient_samples")
        val meanA = valuesA.average(); val meanB = valuesB.average()
        val varianceA = valuesA.sumOf { (it - meanA) * (it - meanA) }
        val varianceB = valuesB.sumOf { (it - meanB) * (it - meanB) }
        if (varianceA < 1e-4 || varianceB < 1e-4) return VisualResult("inconclusive", valuesA.size, 0, 0.0, 1.0, "low_texture")
        val covariance = valuesA.indices.sumOf { (valuesA[it] - meanA) * (valuesB[it] - meanB) }
        val correlation = covariance / sqrt(varianceA * varianceB)
        val errors = valuesA.indices.map { abs(valuesA[it] - valuesB[it]) }.sorted()
        val error = errors[errors.size / 2]
        val consistent = errors.count { it < 0.22 }
        val ratio = consistent.toDouble() / valuesA.size
        return when {
            correlation >= 0.65 && ratio >= 0.35 -> VisualResult("compatible", valuesA.size, consistent, correlation, error, "consistent_luminance")
            correlation <= 0.10 && ratio < 0.15 -> VisualResult("potential_misalignment", valuesA.size, consistent, correlation, error, "low_visual_consistency")
            else -> VisualResult("inconclusive", valuesA.size, consistent, correlation, error, "ambiguous_visual_evidence")
        }
    }

    private fun project(local: Vec, bitmap: Bitmap, tanH: Double, tanV: Double): Pair<Int, Int>? {
        if (local.z >= -1e-6) return null
        val nx = (local.x / -local.z) / tanH
        val ny = -(local.y / -local.z) / tanV
        if (nx !in -1.0..1.0 || ny !in -1.0..1.0) return null
        return (((nx + 1) * 0.5 * (bitmap.width - 1)).toInt()) to
            (((ny + 1) * 0.5 * (bitmap.height - 1)).toInt())
    }

    private fun luma(color: Int): Double =
        (0.299 * android.graphics.Color.red(color) + 0.587 * android.graphics.Color.green(color) + 0.114 * android.graphics.Color.blue(color)) / 255.0

    private fun sharedDirections(a: Quaternion, b: Quaternion, h: Double, v: Double): Double {
        var both = 0; var first = 0
        val tanH = kotlin.math.tan(Math.toRadians(h / 2.0)); val tanV = kotlin.math.tan(Math.toRadians(v / 2.0))
        for (row in 0 until GRID_V) for (column in 0 until GRID_H) {
            val lon = 2.0 * PI * (column.toDouble() / GRID_H - 0.5); val lat = PI * (0.5 - row.toDouble() / GRID_V)
            val d = Vec(cos(lat) * sin(lon), cos(lat) * cos(lon), sin(lat))
            val pa = visible(a.conjugate().rotate(d), tanH, tanV); val pb = visible(b.conjugate().rotate(d), tanH, tanV)
            if (pa) first++; if (pa && pb) both++
        }
        return if (first == 0) 0.0 else both.toDouble() / first
    }

    private fun visible(v: Vec, tanH: Double, tanV: Double): Boolean {
        if (v.z >= -1e-6) return false
        return abs(v.x / -v.z) <= tanH && abs(v.y / -v.z) <= tanV
    }

    private data class Frame(val id: String, val path: File, val quaternion: Quaternion)
    private data class VisualResult(val status: String, val samples: Int, val consistent: Int, val correlation: Double, val error: Double, val reason: String)
    private data class Vec(val x: Double, val y: Double, val z: Double)
    private data class Quaternion(val w: Double, val x: Double, val y: Double, val z: Double) {
        fun normalized(): Quaternion { val n = sqrt(w*w+x*x+y*y+z*z); require(n > 1e-12); return Quaternion(w/n,x/n,y/n,z/n) }
        fun conjugate() = Quaternion(w, -x, -y, -z)
        fun rotate(v: Vec): Vec { val tx=2*(y*v.z-z*v.y); val ty=2*(z*v.x-x*v.z); val tz=2*(x*v.y-y*v.x); return Vec(v.x+w*tx+(y*tz-z*ty), v.y+w*ty+(z*tx-x*tz), v.z+w*tz+(x*ty-y*tx)) }
    }
    companion object { private const val GRID_H = 48; private const val GRID_V = 24; private const val MIN_SAMPLES = 24; private const val MIN_OVERLAP = 0.08 }
}
