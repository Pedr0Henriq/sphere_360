package com.example.sphere_360

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Color
import android.graphics.Matrix
import android.media.ExifInterface
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.File
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import kotlin.math.PI
import kotlin.math.abs
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.sin

/**
 * Primeira geração nativa, offline e deliberadamente simples do panorama.
 *
 * Ela usa somente a geometria persistida da sessão: FOV e quaternion de cada
 * frame. O resultado não tenta resolver paralaxe, exposição ou emendas; essas
 * melhorias continuam no pipeline experimental Python.
 */
internal class SpherePanoramaGenerator {
    private val executor: ExecutorService = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    fun generate(
        sessionDirectoryPath: String,
        strategyId: String?,
        poseRefinementId: String?,
        result: MethodChannel.Result,
    ) {
        executor.execute {
            val sessionDirectory = File(sessionDirectoryPath)
            val generatedNames = listOf(
                "panorama.jpg",
                "panorama_blend.jpg",
                "panorama_max.jpg",
                "panorama_reference_sem_pdi.jpg",
                "panorama_reference_pdi.jpg",
                "composition_report.json",
                "panorama_report.json",
            )
            val backups = generatedNames.mapNotNull { name ->
                val original = File(sessionDirectory, name)
                if (!original.isFile) return@mapNotNull null
                val backup = File(sessionDirectory, ".${name}.previous")
                original.copyTo(backup, overwrite = true)
                original to backup
            }
            try {
                val generated = generateInternal(
                    sessionDirectory,
                    SphereCompositionStrategy.resolve(strategyId),
                    SpherePoseRefinementMode.parse(poseRefinementId),
                )
                backups.forEach { (_, backup) -> backup.delete() }
                mainHandler.post { result.success(generated) }
            } catch (error: Throwable) {
                // Uma regeneração que falhe não deixa uma panorâmica parcial
                // no lugar da versão anterior.
                generatedNames.forEach { name -> File(sessionDirectory, name).delete() }
                backups.forEach { (original, backup) ->
                    if (backup.isFile) backup.copyTo(original, overwrite = true)
                    backup.delete()
                }
                mainHandler.post {
                    result.error(
                        "PANORAMA_GENERATION_ERROR",
                        error.message ?: error.javaClass.simpleName,
                        null,
                    )
                }
            }
        }
    }

    fun dispose() {
        executor.shutdownNow()
    }

    private fun generateInternal(
        sessionDirectory: File,
        resolution: SphereCompositionStrategy.Resolution,
        poseRefinementMode: SpherePoseRefinementMode,
    ): Map<String, Any> = SphereReferencePanoramaGenerator().generate(
        sessionDirectory,
        resolution.requested,
        poseRefinementMode,
    )

    // Mantido apenas para comparação/rollback local; não é chamado pelo
    // processamento normal da aplicação.
    @Suppress("UNUSED_PARAMETER")
    private fun generateLegacyInternal(
        sessionDirectory: File,
        resolution: SphereCompositionStrategy.Resolution,
    ): Map<String, Any> {
        require(sessionDirectory.isDirectory) { "Diretório da sessão não encontrado." }
        val manifestFile = File(sessionDirectory, "session.json")
        require(manifestFile.isFile) { "session.json não encontrado." }

        val manifest = JSONObject(manifestFile.readText())
        val horizontalFov = manifest.optDouble("horizontalFov", Double.NaN)
        val verticalFov = manifest.optDouble("verticalFov", Double.NaN)
        require(horizontalFov.isFinite() && verticalFov.isFinite()) {
            "FOV ausente ou inválido na sessão."
        }

        val framesJson = manifest.optJSONArray("frames")
            ?: error("session.json não contém frames.")
        val frames = mutableListOf<FrameInput>()
        val warnings = mutableListOf<String>()

        for (index in 0 until framesJson.length()) {
            val raw = framesJson.optJSONObject(index) ?: continue
            val orientation = raw.optJSONObject("orientation")
            if (orientation == null) {
                warnings += "frame ${index + 1}: quaternion ausente"
                continue
            }
            val pathValue = raw.optString("path", "")
            val path = resolveFramePath(sessionDirectory, pathValue)
            if (!path.isFile) {
                warnings += "frame ${index + 1}: imagem ausente (${path.path})"
                continue
            }
            frames += FrameInput(
                path = path,
                quaternion = Quaternion(
                    orientation.optDouble("w", 0.0),
                    orientation.optDouble("x", 0.0),
                    orientation.optDouble("y", 0.0),
                    orientation.optDouble("z", 0.0),
                ).normalized(),
            )
        }
        require(frames.isNotEmpty()) { "Nenhuma fotografia com quaternion válido." }

        val width = 2048
        val height = 1024
        val pixelCount = width * height
        val red = FloatArray(pixelCount)
        val green = FloatArray(pixelCount)
        val blue = FloatArray(pixelCount)
        val weights = FloatArray(pixelCount)
        val overlap = IntArray(pixelCount)
        val maxScores = FloatArray(pixelCount) { -1f }
        val maxPixels = IntArray(pixelCount)
        val sourceIndices = IntArray(pixelCount) { -1 }
        val minimumColors = IntArray(pixelCount) { Color.rgb(255, 255, 255) }
        val maximumColors = IntArray(pixelCount)

        val globalX = FloatArray(pixelCount)
        val globalY = FloatArray(pixelCount)
        val globalZ = FloatArray(pixelCount)
        for (y in 0 until height) {
            val elevation = (0.5 - (y + 0.5) / height) * PI
            val cosElevation = cos(elevation)
            val sinElevation = sin(elevation)
            for (x in 0 until width) {
                val heading = ((x + 0.5) / width - 0.5) * 2.0 * PI
                val index = y * width + x
                globalX[index] = (cosElevation * sin(heading)).toFloat()
                globalY[index] = (cosElevation * cos(heading)).toFloat()
                globalZ[index] = sinElevation.toFloat()
            }
        }

        for ((frameIndex, frame) in frames.withIndex()) {
            val bitmap = loadOrientedBitmap(frame.path)
            val pixels = IntArray(bitmap.width * bitmap.height)
            bitmap.getPixels(pixels, 0, bitmap.width, 0, 0, bitmap.width, bitmap.height)
            projectFrame(
                frame.quaternion,
                pixels,
                bitmap.width,
                bitmap.height,
                width,
                height,
                horizontalFov,
                verticalFov,
                globalX,
                globalY,
                globalZ,
                red,
                green,
                blue,
                weights,
                overlap,
                maxScores,
                maxPixels,
                sourceIndices,
                minimumColors,
                maximumColors,
                frameIndex,
            )
            bitmap.recycle()
        }

        val panorama = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        val panoramaBlend = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        val panoramaMax = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        val mask = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        val overlapMap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        val contributionMap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        val sourceIndexMap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        val disagreementMap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        val outputPixels = IntArray(pixelCount)
        val maxOutputPixels = IntArray(pixelCount)
        val maskPixels = IntArray(pixelCount)
        val overlapPixels = IntArray(pixelCount)
        val contributionPixels = IntArray(pixelCount)
        val sourceIndexPixels = IntArray(pixelCount)
        val disagreementPixels = IntArray(pixelCount)
        var covered = 0
        var maxOverlap = 0
        var disagreementSum = 0.0
        var disagreementMax = 0
        for (index in 0 until pixelCount) {
            val weight = weights[index]
            if (weight > 0f) {
                covered++
                outputPixels[index] = Color.rgb(
                    (red[index] / weight).toInt().coerceIn(0, 255),
                    (green[index] / weight).toInt().coerceIn(0, 255),
                    (blue[index] / weight).toInt().coerceIn(0, 255),
                )
                maxOutputPixels[index] = maxPixels[index]
                maskPixels[index] = Color.WHITE
            } else {
                outputPixels[index] = Color.BLACK
                maxOutputPixels[index] = Color.BLACK
                maskPixels[index] = Color.BLACK
            }
            maxOverlap = max(maxOverlap, overlap[index])
            val intensity = (overlap[index].toFloat() / max(1, frames.size) * 255f)
                .toInt().coerceIn(0, 255)
            overlapPixels[index] = Color.rgb(intensity, intensity, intensity)
            contributionPixels[index] = Color.rgb(intensity, intensity, intensity)
            val sourceIndex = sourceIndices[index]
            sourceIndexPixels[index] = if (sourceIndex < 0) {
                Color.BLACK
            } else {
                val hue = ((sourceIndex + 1) * 47) % 255
                Color.rgb(hue, (hue * 3) % 255, (hue * 7) % 255)
            }
            val minimumColor = minimumColors[index]
            val maximumColor = maximumColors[index]
            val disagreement = if (overlap[index] > 1) {
                max(
                    Color.red(maximumColor) - Color.red(minimumColor),
                    max(
                        Color.green(maximumColor) - Color.green(minimumColor),
                        Color.blue(maximumColor) - Color.blue(minimumColor),
                    ),
                )
            } else {
                0
            }
            disagreementSum += disagreement
            disagreementMax = max(disagreementMax, disagreement)
            disagreementPixels[index] = Color.rgb(disagreement, 0, 0)
        }
        val seamComposition = SphereSeamComposer.compose(
            maxPixels = maxOutputPixels,
            blendPixels = outputPixels,
            sourceIndices = sourceIndices,
            width = width,
            height = height,
            strategy = resolution.executed,
        )
        panorama.setPixels(seamComposition.pixels, 0, width, 0, 0, width, height)
        panoramaBlend.setPixels(outputPixels, 0, width, 0, 0, width, height)
        panoramaMax.setPixels(maxOutputPixels, 0, width, 0, 0, width, height)
        mask.setPixels(maskPixels, 0, width, 0, 0, width, height)
        overlapMap.setPixels(overlapPixels, 0, width, 0, 0, width, height)
        contributionMap.setPixels(contributionPixels, 0, width, 0, 0, width, height)
        sourceIndexMap.setPixels(sourceIndexPixels, 0, width, 0, 0, width, height)
        disagreementMap.setPixels(disagreementPixels, 0, width, 0, 0, width, height)

        val panoramaFile = File(sessionDirectory, "panorama.jpg")
        val blendFile = File(sessionDirectory, "panorama_blend.jpg")
        val maxFeatherFile = File(sessionDirectory, "panorama_max_feather.jpg")
        val maskFile = File(sessionDirectory, "coverage_mask.png")
        val overlapFile = File(sessionDirectory, "overlap_map.png")
        val maxFile = File(sessionDirectory, "panorama_max.jpg")
        val contributionFile = File(sessionDirectory, "contribution_count.png")
        val sourceIndexFile = File(sessionDirectory, "source_index_map.png")
        val disagreementFile = File(sessionDirectory, "disagreement_heatmap.png")
        panoramaFile.outputStream().use { panorama.compress(Bitmap.CompressFormat.JPEG, 92, it) }
        maxFeatherFile.outputStream().use { panorama.compress(Bitmap.CompressFormat.JPEG, 92, it) }
        blendFile.outputStream().use { panoramaBlend.compress(Bitmap.CompressFormat.JPEG, 92, it) }
        maxFile.outputStream().use { panoramaMax.compress(Bitmap.CompressFormat.JPEG, 92, it) }
        maskFile.outputStream().use { mask.compress(Bitmap.CompressFormat.PNG, 100, it) }
        overlapFile.outputStream().use { overlapMap.compress(Bitmap.CompressFormat.PNG, 100, it) }
        contributionFile.outputStream().use { contributionMap.compress(Bitmap.CompressFormat.PNG, 100, it) }
        sourceIndexFile.outputStream().use { sourceIndexMap.compress(Bitmap.CompressFormat.PNG, 100, it) }
        disagreementFile.outputStream().use { disagreementMap.compress(Bitmap.CompressFormat.PNG, 100, it) }
        panorama.recycle()
        panoramaBlend.recycle()
        panoramaMax.recycle()
        mask.recycle()
        overlapMap.recycle()
        contributionMap.recycle()
        sourceIndexMap.recycle()
        disagreementMap.recycle()

        val coveragePercent = covered.toDouble() / pixelCount * 100.0
        val report = JSONObject()
            .put("method", "native_quaternion_equirectangular")
            .put("photosProcessed", frames.size)
            .put("photosInManifest", framesJson.length())
            .put("horizontalFov", horizontalFov)
            .put("verticalFov", verticalFov)
            .put("width", width)
            .put("height", height)
            .put("projectedPixelPercent", coveragePercent)
            .put("uncoveredPixelPercent", 100.0 - coveragePercent)
            .put("maxOverlap", maxOverlap)
            .put("composition", resolution.executed.name)
            .put("requestedComposition", resolution.requested)
            .put("executedComposition", resolution.executed.name)
            .put("fallbackUsed", resolution.fallbackUsed)
            .put("fallbackReason", resolution.fallbackReason)
            .put("seamPixels", seamComposition.seamPixels)
            .put("featherPixels", seamComposition.featherPixels)
            .put("pixelsModified", seamComposition.pixelsModified)
            .put("invalidPixels", seamComposition.invalidPixels)
            .put("artificiallyDarkenedPixels", seamComposition.artificiallyDarkenedPixels)
            .put("meanBlendDistanceRgb", seamComposition.meanBlendDistanceRgb)
            .put("meanBlendDistanceUnit", "euclidean_rgb_0_441.6729559")
            .put("blendPath", blendFile.path)
            .put("panoramaBlendPath", blendFile.path)
            .put("maxFeatherPath", maxFeatherFile.path)
            .put("maxPath", maxFile.path)
            .put("sourceIndexMapPath", sourceIndexFile.path)
            .put("contributionCountPath", contributionFile.path)
            .put("disagreementHeatmapPath", disagreementFile.path)
            .put("meanDisagreement", disagreementSum / pixelCount)
            .put("maxDisagreement", disagreementMax)
            .put("warnings", warnings)
        val reportFile = File(sessionDirectory, "panorama_report.json")
        reportFile.writeText(report.toString(2))
        File(sessionDirectory, "composition_report.json").writeText(report.toString(2))

        return mapOf(
            "path" to panoramaFile.path,
            "maxPath" to maxFile.path,
            "width" to width,
            "height" to height,
            "coveragePercent" to coveragePercent,
            "reportPath" to reportFile.path,
            "warnings" to warnings,
        )
    }

    private fun resolveFramePath(sessionDirectory: File, rawPath: String): File {
        val direct = File(rawPath)
        if (direct.isFile) return direct
        val byName = File(sessionDirectory, direct.name)
        if (byName.isFile) return byName
        return if (direct.isAbsolute) direct else File(sessionDirectory, rawPath)
    }

    private fun loadOrientedBitmap(file: File): Bitmap {
        val source = BitmapFactory.decodeFile(file.path)
            ?: error("Não foi possível decodificar ${file.path}")
        val exif = ExifInterface(file.path)
        val orientation = exif.getAttributeInt(
            ExifInterface.TAG_ORIENTATION,
            ExifInterface.ORIENTATION_NORMAL,
        )
        val matrix = Matrix()
        when (orientation) {
            ExifInterface.ORIENTATION_ROTATE_90 -> matrix.postRotate(90f)
            ExifInterface.ORIENTATION_ROTATE_180 -> matrix.postRotate(180f)
            ExifInterface.ORIENTATION_ROTATE_270 -> matrix.postRotate(270f)
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> matrix.setScale(-1f, 1f)
            ExifInterface.ORIENTATION_FLIP_VERTICAL -> matrix.setScale(1f, -1f)
        }
        if (matrix.isIdentity) return source
        val transformed = Bitmap.createBitmap(
            source,
            0,
            0,
            source.width,
            source.height,
            matrix,
            true,
        )
        if (transformed !== source) source.recycle()
        return transformed
    }

    private fun projectFrame(
        quaternion: Quaternion,
        source: IntArray,
        sourceWidth: Int,
        sourceHeight: Int,
        outputWidth: Int,
        outputHeight: Int,
        horizontalFov: Double,
        verticalFov: Double,
        globalX: FloatArray,
        globalY: FloatArray,
        globalZ: FloatArray,
        red: FloatArray,
        green: FloatArray,
        blue: FloatArray,
        weights: FloatArray,
        overlap: IntArray,
        maxScores: FloatArray,
        maxPixels: IntArray,
        sourceIndices: IntArray,
        minimumColors: IntArray,
        maximumColors: IntArray,
        frameIndex: Int,
    ) {
        val q = quaternion.conjugate()
        val tanH = kotlin.math.tan(Math.toRadians(horizontalFov / 2.0))
        val tanV = kotlin.math.tan(Math.toRadians(verticalFov / 2.0))
        for (index in globalX.indices) {
            val local = q.rotate(globalX[index], globalY[index], globalZ[index])
            if (local.z >= -1e-6) continue
            val normalizedX = (local.x / -local.z) / tanH
            val normalizedY = -(local.y / -local.z) / tanV
            if (normalizedX < -1.0 || normalizedX > 1.0 ||
                normalizedY < -1.0 || normalizedY > 1.0
            ) continue
            val sourceX = ((normalizedX + 1.0) * 0.5 * (sourceWidth - 1)).toInt()
            val sourceY = ((normalizedY + 1.0) * 0.5 * (sourceHeight - 1)).toInt()
            val color = source[sourceY * sourceWidth + sourceX]
            val centerWeight = (1.0 - max(abs(normalizedX), abs(normalizedY)))
                .coerceIn(0.05, 1.0).toFloat()
            red[index] += Color.red(color) * centerWeight
            green[index] += Color.green(color) * centerWeight
            blue[index] += Color.blue(color) * centerWeight
            weights[index] += centerWeight
            overlap[index]++
            if (centerWeight > maxScores[index]) {
                maxScores[index] = centerWeight
                maxPixels[index] = color
                sourceIndices[index] = frameIndex
            }
            val oldMinimum = minimumColors[index]
            val oldMaximum = maximumColors[index]
            minimumColors[index] = Color.rgb(
                kotlin.math.min(Color.red(oldMinimum), Color.red(color)),
                kotlin.math.min(Color.green(oldMinimum), Color.green(color)),
                kotlin.math.min(Color.blue(oldMinimum), Color.blue(color)),
            )
            maximumColors[index] = Color.rgb(
                max(Color.red(oldMaximum), Color.red(color)),
                max(Color.green(oldMaximum), Color.green(color)),
                max(Color.blue(oldMaximum), Color.blue(color)),
            )
        }
    }

    private data class FrameInput(
        val path: File,
        val quaternion: Quaternion,
    )

    private data class Vector(val x: Double, val y: Double, val z: Double)

    private data class Quaternion(
        val w: Double,
        val x: Double,
        val y: Double,
        val z: Double,
    ) {
        fun normalized(): Quaternion {
            val norm = kotlin.math.sqrt(w * w + x * x + y * y + z * z)
            require(norm > 1e-12) { "Quaternion inválido." }
            return Quaternion(w / norm, x / norm, y / norm, z / norm)
        }

        fun conjugate(): Quaternion = Quaternion(w, -x, -y, -z)

        fun rotate(xValue: Float, yValue: Float, zValue: Float): Vector {
            val x = xValue.toDouble()
            val y = yValue.toDouble()
            val z = zValue.toDouble()
            val tx = 2.0 * (this.y * z - this.z * y)
            val ty = 2.0 * (this.z * x - this.x * z)
            val tz = 2.0 * (this.x * y - this.y * x)
            return Vector(
                x + w * tx + (this.y * tz - this.z * ty),
                y + w * ty + (this.z * tx - this.x * tz),
                z + w * tz + (this.x * ty - this.y * tx),
            )
        }
    }
}
