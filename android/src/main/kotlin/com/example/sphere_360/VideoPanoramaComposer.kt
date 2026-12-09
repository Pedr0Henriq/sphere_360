package com.example.sphere_360

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.os.SystemClock
import org.json.JSONObject
import java.io.File
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.sin

/** Stitches a bounded set of video frames using the shared equirectangular warp and ICM. */
internal class VideoPanoramaComposer {
    private val reference = SphereReferencePanoramaGenerator()

    fun compose(
        directory: File,
        frames: List<SphereReferencePanoramaGenerator.Frame>,
        visuallyValidated: Boolean,
        visualStatus: String,
        checkCancelled: () -> Unit,
        progress: (Double) -> Unit,
    ): Map<String, Any> {
        require(frames.size in 2..96) { "A composição precisa de 2 a 96 frames calibrados." }
        val started = SystemClock.elapsedRealtime()
        val lowWidth = 384
        val lowHeight = 192
        val low = frames.mapIndexed { index, frame ->
            checkCancelled()
            progress(.15 * index / frames.size)
            reference.project(frame, lowWidth, lowHeight)
        }
        val photometryStart = SystemClock.elapsedRealtime()
        val photo = VideoPhotometry.balance(low)
        low.forEachIndexed { index, projection ->
            for (p in projection.pixels.indices) if (projection.valid[p]) {
                projection.pixels[p] = VideoPhotometry.apply(projection.pixels[p], photo.gains[index])
            }
        }
        val seamStart = SystemClock.elapsedRealtime()
        val labels = reference.seamLabels(low, lowWidth, lowHeight)
        val renderingStart = SystemClock.elapsedRealtime()

        val width = 2048
        val height = 1024
        val pixels = IntArray(width * height)
        val sources = IntArray(pixels.size) { -1 }
        val alternate = IntArray(pixels.size) { -1 }
        val blend = IntArray(pixels.size)
        val longitudeCos = DoubleArray(width) { cos(2 * PI * (it + .5) / width - PI) }
        val longitudeSin = DoubleArray(width) { sin(2 * PI * (it + .5) / width - PI) }
        val latitudeCos = DoubleArray(height) { cos(PI / 2 - PI * (it + .5) / height) }
        val latitudeSin = DoubleArray(height) { sin(PI / 2 - PI * (it + .5) / height) }

        for (p in pixels.indices) {
            val x = p % width
            val y = p / width
            val source = labelAt(labels, x, y, width, height, lowWidth, lowHeight)
            sources[p] = source
            if (source < 0) continue
            // One overlapping source is enough for a restricted two-pixel band.
            for ((dx, dy) in NEIGHBORS) {
                val neighbor = labelAt(labels, (x + dx + width) % width, (y + dy).coerceIn(0, height - 1),
                    width, height, lowWidth, lowHeight)
                if (neighbor >= 0 && neighbor != source) {
                    alternate[p] = neighbor
                    break
                }
            }
        }

        fun warp(index: Int, holesOnly: Boolean) {
            checkCancelled()
            val frame = frames[index]
            val bitmap = checkNotNull(BitmapFactory.decodeFile(frame.path.path))
            val q = frame.quaternion.conjugate()
            try {
                for (y in 0 until height) {
                    if (y % 64 == 0) checkCancelled()
                    val cl = latitudeCos[y]
                    val sl = latitudeSin[y]
                    for (x in 0 until width) {
                        val p = y * width + x
                        if (holesOnly) {
                            if (pixels[p] != 0) continue
                        } else if (sources[p] != index && alternate[p] != index) continue
                        val ray = q.rotate(cl * longitudeCos[x], cl * longitudeSin[x], sl)
                        val depth = -ray.z
                        if (depth <= 1e-4) continue
                        val u = frame.k.cx + frame.k.fx * ray.x / depth
                        val v = frame.k.cy - frame.k.fy * ray.y / depth
                        if (u < .5 || v < .5 || u >= bitmap.width - 1.5 || v >= bitmap.height - 1.5) continue
                        val color = VideoPhotometry.apply(reference.sample(bitmap, u, v), photo.gains[index])
                        if (holesOnly || sources[p] == index) {
                            pixels[p] = color
                            sources[p] = index
                        } else blend[p] = color
                    }
                }
            } finally {
                bitmap.recycle()
            }
        }

        for (index in frames.indices) {
            warp(index, false)
            progress(.35 + .36 * (index + 1) / frames.size)
        }
        for (index in frames.indices) {
            if (pixels.none { it == 0 }) break
            warp(index, true)
        }
        var blendedPixels = 0
        var coveredWeight = 0.0
        var totalWeight = 0.0
        val coverage = IntArray(pixels.size) { Color.BLACK }
        val contributed = java.util.BitSet(frames.size)
        for (p in pixels.indices) {
            val first = pixels[p]
            val weight = latitudeCos[p / width]
            totalWeight += weight
            if (first == 0) continue
            coverage[p] = Color.WHITE
            contributed.set(sources[p])
            coveredWeight += weight
            val second = blend[p]
            if (second != 0 && alternate[p] != sources[p] && colorDifference(first, second) <= 31) {
                pixels[p] = Color.rgb(
                    (3 * Color.red(first) + Color.red(second)) / 4,
                    (3 * Color.green(first) + Color.green(second)) / 4,
                    (3 * Color.blue(first) + Color.blue(second)) / 4,
                )
                contributed.set(alternate[p])
                blendedPixels++
            }
        }
        val coveragePercent = coveredWeight * 100 / totalWeight
        checkCancelled()
        writeBitmap(directory, "coverage_mask.png", coverage, width, height, Bitmap.CompressFormat.PNG)
        val overlap = IntArray(labels.size) { p ->
            val count = low.count { it.valid[p] }.coerceAtMost(8)
            val value = if (count == 0) 0 else 40 + 26 * count
            Color.rgb(value, value, value)
        }
        writeBitmap(directory, "overlap_map.png", overlap, lowWidth, lowHeight, Bitmap.CompressFormat.PNG)
        val seams = IntArray(labels.size) { p ->
            val x = p % lowWidth
            val y = p / lowWidth
            val right = y * lowWidth + (x + 1) % lowWidth
            val bottom = (y + 1).coerceAtMost(lowHeight - 1) * lowWidth + x
            if (labels[p] >= 0 && (labels[right] != labels[p] || labels[bottom] != labels[p])) Color.WHITE else Color.BLACK
        }
        writeBitmap(directory, "seam_map.png", seams, lowWidth, lowHeight, Bitmap.CompressFormat.PNG)
        val final = File(directory, "panorama.jpg")
        val staged = writeBitmap(directory, "panorama.pending.jpg", pixels, width, height, Bitmap.CompressFormat.JPEG)
        reference.writeGpano(staged, width, height)
        val warnings = buildList {
            if (!visuallyValidated) add("Panorama de diagnóstico geometricamente não validado; orientações originais dos sensores.")
            if (coveragePercent < 99.99) add("Composição com regiões descobertas.")
        }
        val report = mapOf(
            "resultType" to if (visuallyValidated) "visually_refined" else "sensor_diagnostic",
            "geometricallyValidated" to visuallyValidated, "visualRefinementStatus" to visualStatus,
            "orientationSource" to if (visuallyValidated) "visual_refinement" else "original_sensors",
            "sourceResolutionPolicy" to "original_decoded_crop",
            "width" to width, "height" to height, "sphericalCoveragePercent" to coveragePercent,
            "framesProvided" to frames.size, "framesUsedForComposition" to contributed.cardinality(),
            "seamOptimization" to "wrapped_icm_384x192", "blend" to "two_valid_sources_with_rgb_gate",
            "blendedPixels" to blendedPixels, "overlapsUsedForRgbGains" to photo.overlaps,
            "meanAbsoluteLogRgbOverlapBefore" to photo.before, "meanAbsoluteLogRgbOverlapAfter" to photo.after,
            "rgbGains" to photo.gains.map { it.toList() }, "gpano" to true,
            "projectionMs" to photometryStart - started, "photometryMs" to seamStart - photometryStart,
            "seamOptimizationMs" to renderingStart - seamStart,
            "processingTimeMs" to SystemClock.elapsedRealtime() - started, "warnings" to warnings,
        )
        val reportFile = File(directory, "panorama_report.json")
        val tempReport = File(directory, "panorama_report.json.tmp")
        tempReport.writeText(JSONObject(report).toString(2))
        checkCancelled()
        check(tempReport.renameTo(reportFile) && staged.renameTo(final)) { "Não foi possível salvar o panorama." }
        progress(1.0)
        return mapOf("resultType" to if (visuallyValidated) "visually_refined" else "sensor_diagnostic",
            "geometricallyValidated" to visuallyValidated, "path" to final.path, "width" to width, "height" to height,
            "coveragePercent" to coveragePercent, "reportPath" to reportFile.path, "warnings" to warnings,
            "framesUsedForComposition" to (report.getValue("framesUsedForComposition") as Int))
    }

    private fun labelAt(labels: IntArray, x: Int, y: Int, width: Int, height: Int, lowWidth: Int, lowHeight: Int): Int =
        labels[y * lowHeight / height * lowWidth + x * lowWidth / width]

    private fun colorDifference(a: Int, b: Int): Int = maxOf(abs(Color.red(a) - Color.red(b)),
        abs(Color.green(a) - Color.green(b)), abs(Color.blue(a) - Color.blue(b)))

    private fun writeBitmap(directory: File, name: String, pixels: IntArray, width: Int, height: Int,
                            format: Bitmap.CompressFormat): File {
        val file = File(directory, name)
        val bitmap = Bitmap.createBitmap(pixels, width, height, Bitmap.Config.ARGB_8888)
        try {
            file.outputStream().use { check(bitmap.compress(format, 95, it)) }
        } finally {
            bitmap.recycle()
        }
        return file
    }

    companion object {
        private val NEIGHBORS = arrayOf(-2 to 0, 2 to 0, 0 to -2, 0 to 2)
    }
}
