package com.example.sphere_360

import android.graphics.Bitmap
import android.graphics.Color
import org.json.JSONObject
import java.io.File
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/**
 * Orquestrador offline determinístico do pós-processamento Android.
 *
 * Ele não altera JPEGs originais, session.json ou quaternions. Recebe os
 * candidatos já projetados pelo gerador, mede cobertura e descontinuidades nas
 * emendas e promove uma cópia versionada somente quando a evidência é melhor.
 */
internal class SpherePostProcessingAgent {
    data class Candidate(
        val id: String,
        val file: File,
        val pixels: IntArray,
    )

    data class Selection(
        val selected: Candidate,
        val evaluated: List<Map<String, Any>>,
        val decisions: List<String>,
        val rejected: List<String>,
        val reportFile: File,
    )

    fun select(
        sessionDirectory: File,
        finalFile: File,
        candidates: List<Candidate>,
        labels: IntArray,
        lowWidth: Int,
        lowHeight: Int,
        covered: BooleanArray,
        width: Int,
        height: Int,
    ): Selection {
        require(candidates.isNotEmpty()) { "Nenhum candidato de pós-processamento." }
        val runId = "${System.currentTimeMillis()}_${System.nanoTime() % 1_000_000L}"
        val output = File(File(sessionDirectory, "post_processing"), runId).apply { mkdirs() }
        val referenceCoverage = covered.count { it }.toDouble() / covered.size * 100.0
        val evaluated = candidates.map { candidate ->
            val metrics = analyze(candidate.pixels, labels, lowWidth, lowHeight, covered, width, height)
                .toMutableMap()
            metrics["strategy"] = candidate.id
            metrics
        }
        val valid = evaluated.filter {
            (it["coveragePercent"] as Double) + 1e-6 >= referenceCoverage - .25
        }
        val decisions = mutableListOf(
            "preserve_reference_coverage_as_minimum",
            "score_boundary_discontinuity_dark_pixels_and_coverage",
        )
        val rejected = mutableListOf<String>()
        val chosen = if (valid.isEmpty()) {
            decisions += "no_candidate_passed_coverage;preserve_first_candidate"
            candidates.first()
        } else {
            val byId = candidates.associateBy { it.id }
            val bestId = valid.maxWithOrNull(compareBy<Map<String, Any>> {
                -(it["qualityScore"] as Double)
            }.thenBy { it["strategy"] as String })!!["strategy"] as String
            decisions += "selected_${bestId}_after_deterministic_quality_comparison"
            valid.forEach {
                val id = it["strategy"] as String
                if (id != bestId) rejected += "$id:lower_quality_score"
            }
            byId.getValue(bestId)
        }
        candidates.filter { it.id != chosen.id }.forEach {
            if (it.id !in rejected.map { reason -> reason.substringBefore(':') }) {
                rejected += "${it.id}:not_selected"
            }
        }

        candidates.forEach { candidate ->
            Files.copy(candidate.file.toPath(), File(output, "panorama_${candidate.id.lowercase()}.jpg").toPath(), StandardCopyOption.REPLACE_EXISTING)
        }
        Files.copy(chosen.file.toPath(), finalFile.toPath(), StandardCopyOption.REPLACE_EXISTING)
        val selectedMetrics = evaluated.first { it["strategy"] == chosen.id }
        val report = JSONObject()
            .put("sessionId", sessionDirectory.name)
            .put("runId", runId)
            .put("selectedStrategy", chosen.id)
            .put("evaluatedStrategies", candidates.map { it.id })
            .put("decisions", decisions)
            .put("rejectedCorrections", rejected)
            .put("metricsBefore", evaluated.first().toJsonObject())
            .put("metricsAfter", selectedMetrics.toJsonObject())
            .put("outputPath", finalFile.path)
            .put("offline", true)
            .put("agent", "SpherePostProcessingAgent")
        val reportFile = File(output, "post_processing_report.json")
        reportFile.writeText(report.toString(2))
        return Selection(chosen, evaluated, decisions, rejected, reportFile)
    }

    private fun analyze(
        pixels: IntArray,
        labels: IntArray,
        lowWidth: Int,
        lowHeight: Int,
        covered: BooleanArray,
        width: Int,
        height: Int,
    ): Map<String, Any> {
        var boundaryCount = 0
        var boundaryDistance = 0.0
        var darkPixels = 0
        var coveredPixels = 0
        for (p in covered.indices) {
            if (!covered[p]) continue
            coveredPixels++
            val c = pixels[p]
            if (Color.red(c) <= 3 && Color.green(c) <= 3 && Color.blue(c) <= 3) darkPixels++
        }
        for (y in 0 until lowHeight) for (x in 0 until lowWidth) {
            val p = y * lowWidth + x
            val label = labels[p]
            val right = labels[y * lowWidth + if (x == lowWidth - 1) 0 else x + 1]
            val down = labels[min(lowHeight - 1, y + 1) * lowWidth + x]
            if (label < 0) continue
            if (label != right) {
                val a = pixels[(min(height - 1, y * height / lowHeight)) * width + min(width - 1, x * width / lowWidth)]
                val b = pixels[(min(height - 1, y * height / lowHeight)) * width + min(width - 1, ((x + 1) * width / lowWidth) % width)]
                boundaryDistance += rgbDistance(a, b)
                boundaryCount++
            }
            if (label != down) {
                val a = pixels[(min(height - 1, y * height / lowHeight)) * width + min(width - 1, x * width / lowWidth)]
                val b = pixels[min(height - 1, ((y + 1) * height / lowHeight)) * width + min(width - 1, x * width / lowWidth)]
                boundaryDistance += rgbDistance(a, b)
                boundaryCount++
            }
        }
        val meanBoundary = if (boundaryCount == 0) 0.0 else boundaryDistance / boundaryCount
        val coverage = coveredPixels.toDouble() / covered.size * 100.0
        val darkFraction = if (coveredPixels == 0) 1.0 else darkPixels.toDouble() / coveredPixels
        val qualityScore = meanBoundary + darkFraction * 120.0 + (100.0 - coverage) * 10.0
        return mapOf(
            "coveragePercent" to coverage,
            "uncoveredPixels" to covered.count { !it },
            "boundaryPixels" to boundaryCount,
            "meanBoundaryRgbDistance" to meanBoundary,
            "darkCoveredPixels" to darkPixels,
            "darkCoveredFraction" to darkFraction,
            "qualityScore" to qualityScore,
        )
    }

    private fun rgbDistance(a: Int, b: Int): Double {
        val dr = (Color.red(a) - Color.red(b)).toDouble()
        val dg = (Color.green(a) - Color.green(b)).toDouble()
        val db = (Color.blue(a) - Color.blue(b)).toDouble()
        return kotlin.math.sqrt(dr * dr + dg * dg + db * db)
    }

    private fun Map<String, Any>.toJsonObject(): JSONObject {
        val json = JSONObject()
        forEach { (key, value) -> json.put(key, value) }
        return json
    }
}
