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
        refinementMode: SpherePoseRefinementMode = SpherePoseRefinementMode.VISUAL_REFINEMENT,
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
            val (orientedW, orientedH) = decodeOrientedSize(path)
            val q = Quaternion(
                orientation.getDouble("w"), orientation.getDouble("x"),
                orientation.getDouble("y"), orientation.getDouble("z"),
            ).normalized()
            val k = intrinsics(manifest, calibration, orientedW, orientedH, path)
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

        val useCompactLow = frames.size > 20
        val lowW = if (useCompactLow) 512 else 1024
        val lowH = if (useCompactLow) 256 else 512
        val lowStage = computeSeamLabelsGainsAndMultiBand(frames, lowW, lowH)
        val labels = lowStage.labels
        val gains = lowStage.gains
        val width = 4096
        val height = 2048
        val seamBand = computeSeamBand(
            labels,
            lowW,
            lowH,
            radius = if (useCompactLow) 3 else 6,
        )
        val feathered = composeHigh(
            frames,
            labels,
            gains,
            width,
            height,
            lowW,
            lowH,
            seamBand = seamBand,
            multiBandLow = lowStage.multiBandLow,
        )
        val microHolesFilled = SphereMultiBandBlender.fillMicroHoles(
            pixels = feathered.pixels,
            covered = feathered.covered,
            width = width,
            height = height,
        )
        val nadirPatch = SphereNadirPatcher.apply(
            pixels = feathered.pixels,
            covered = feathered.covered,
            width = width,
            height = height,
        )

        val finalFile = File(sessionDirectory, "panorama.jpg")
        val finalBitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        finalBitmap.setPixels(feathered.pixels, 0, width, 0, 0, width, height)
        finalFile.outputStream().use { finalBitmap.compress(Bitmap.CompressFormat.JPEG, 95, it) }
        finalBitmap.recycle()
        writeGpano(finalFile, width, height)

        val coverage = feathered.covered.count { it }.toDouble() / (width * height) * 100.0
        val report = JSONObject()
            .put("method", "codigo_algoritmo_sphere360_reference")
            .put("requestedComposition", requested)
            .put("executedComposition", "ICM_COLOR_GRAD_PLUS_MULTIBAND_RGB_LINEAR_4K")
            .put("algorithmSource", "codigo_algoritmo_sphere360/pipeline_panorama_360_kotlin_referencia.py")
            .put("pdiSource", "multiband_laplacian_rgb_4k")
            .put("fallbackUsed", false)
            .put("photosProcessed", frames.size)
            .put("width", width).put("height", height)
            .put("projectedPixelPercent", coverage)
            .put("uncoveredPixelPercent", 100.0 - coverage)
            .put("lowResolution", "${lowW}x${lowH}")
            .put("exposureGains", gains.map { it.g })
            .put("microHolesFilled", microHolesFilled)
            .put("nadirPatchApplied", nadirPatch.applied)
            .put("nadirPatchDegrees", nadirPatch.patchDegrees)
            .put("gpano", true)
            .put("warnings", listOf("DpSeamFinder COLOR_GRAD exato do OpenCV não está incluído; labels usam ICM determinístico compatível com a especificação de referência."))
            .put("pose_refinement", poseReport(poseResult, refinementMode, frames.size))
        val reportFile = File(sessionDirectory, "composition_report.json")
        reportFile.writeText(report.toString(2))
        return mapOf(
            "path" to finalFile.path,
            "width" to width, "height" to height,
            "coveragePercent" to coverage, "reportPath" to reportFile.path,
            "warnings" to listOf("DpSeamFinder COLOR_GRAD exato do OpenCV não está incluído; labels usam ICM determinístico compatível com a especificação de referência."),
        )
    }

    data class RgbGain(val r: Double, val g: Double, val b: Double)
    private data class LowStageResult(
        val labels: IntArray,
        val gains: List<RgbGain>,
        val multiBandLow: Triple<FloatArray, FloatArray, FloatArray>,
    )

    /**
     * Mantém as projeções em baixa resolução isoladas neste escopo para que a
     * memória seja liberada pelo GC antes de alocar o buffer 4K em composeHigh().
     * Calcula seam labels, ganhos globais por canal RGB em espaço linear e as
     * bandas de média/baixa frequência via Multi-Band Blending (Burt & Adelson).
     */
    private fun computeSeamLabelsGainsAndMultiBand(
        frames: List<Frame>,
        lowW: Int,
        lowH: Int,
    ): LowStageResult {
        val low = frames.map { project(it, lowW, lowH) }
        val labels = seamLabels(low, lowW, lowH)
        val gains = exposureGainsRgb(low, frames.size)

        val blender = SphereMultiBandBlender(lowW, lowH, levels = 4)
        val n = lowW * lowH
        val linR = FloatArray(n)
        val linG = FloatArray(n)
        val linB = FloatArray(n)
        val seamW = FloatArray(n)
        for (i in low.indices) {
            val proj = low[i]
            val gain = gains[i]
            val gr = gain.r.toFloat()
            val gg = gain.g.toFloat()
            val gb = gain.b.toFloat()
            for (p in 0 until n) {
                if (proj.valid[p]) {
                    val c = proj.pixels[p]
                    linR[p] = (SRGB_TO_LINEAR[(c shr 16) and 0xff] * gr).coerceIn(0f, 1f)
                    linG[p] = (SRGB_TO_LINEAR[(c shr 8) and 0xff] * gg).coerceIn(0f, 1f)
                    linB[p] = (SRGB_TO_LINEAR[c and 0xff] * gb).coerceIn(0f, 1f)
                    seamW[p] = if (labels[p] == i) 1f else 0f
                } else {
                    linR[p] = 0f
                    linG[p] = 0f
                    linB[p] = 0f
                    seamW[p] = 0f
                }
            }
            blender.feed(linR, linG, linB, proj.valid, seamW)
        }
        val multiBandLow = blender.blend()
        return LowStageResult(labels, gains, multiBandLow)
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
        val lonCos = DoubleArray(width) { cos(PI - 2.0 * PI * (it + .5) / width) }
        val lonSin = DoubleArray(width) { sin(PI - 2.0 * PI * (it + .5) / width) }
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
        // Coarse pass (4x downsampled) uses priority-queue region growing that
        // traverses high-contrast/parallax objects rapidly so seams meet in
        // smooth, low-disagreement areas (floor, walls, ceiling).
        val coarseW = max(16, width / 4)
        val coarseH = max(8, height / 4)
        val coarseProjected = projected.map { downsampleProjection(it, width, height, coarseW, coarseH) }
        val coarseLabels = computeCoarseSeamLabels(coarseProjected, coarseW, coarseH)
        refineSeamLabels(coarseProjected, coarseLabels, coarseW, coarseH, iterations = 4)

        val labels = IntArray(width * height) { -1 }
        for (y in 0 until height) {
            val cy = min(coarseH - 1, y * coarseH / height)
            val coarseRow = cy * coarseW
            val row = y * width
            for (x in 0 until width) {
                val p = row + x
                val candidate = coarseLabels[coarseRow + min(coarseW - 1, x * coarseW / width)]
                if (candidate in projected.indices && projected[candidate].valid[p]) {
                    labels[p] = candidate
                } else {
                    var best = -1
                    var bestScore = -1f
                    for (i in projected.indices) {
                        val frame = projected[i]
                        if (frame.valid[p] && frame.score[p] > bestScore) {
                            best = i
                            bestScore = frame.score[p]
                        }
                    }
                    labels[p] = best
                }
            }
        }
        refineSeamLabels(projected, labels, width, height, iterations = 4)
        return labels
    }

    /**
     * Multi-source Dijkstra seam placement: each frame grows outward from its
     * highest-score center pixel. Traversal cost is very low over pixels with
     * high inter-frame color disagreement (parallax) or strong edges, so the
     * first frame reaching an object claims it whole and seams naturally land
     * in smooth, consistent background regions.
     */
    internal fun computeCoarseSeamLabels(
        projected: List<LowProjection>,
        width: Int,
        height: Int,
    ): IntArray {
        val count = width * height
        val labels = IntArray(count) { -1 }
        if (projected.isEmpty()) return labels
        val gradients = projected.map { computeGradientMap(it, width, height) }
        val dist = FloatArray(count) { Float.POSITIVE_INFINITY }

        // Precompute per-pixel maximum disagreement among valid overlapping frames.
        val disagreement = FloatArray(count)
        for (p in 0 until count) {
            var firstColor = 0
            var hasFirst = false
            var maxDiff = 0f
            for (i in projected.indices) {
                val frame = projected[i]
                if (!frame.valid[p]) continue
                val c = frame.pixels[p]
                if (!hasFirst) {
                    firstColor = c
                    hasFirst = true
                } else {
                    val d = colorDistance(firstColor, c)
                    if (d > maxDiff) maxDiff = d
                }
            }
            disagreement[p] = maxDiff
        }

        data class Node(val pixel: Int, val label: Int, val cost: Float) : Comparable<Node> {
            override fun compareTo(other: Node): Int = cost.compareTo(other.cost)
        }
        val queue = java.util.PriorityQueue<Node>()

        // Seed each frame at its best-score pixel (optical center on the sphere).
        for (i in projected.indices) {
            val frame = projected[i]
            var seed = -1
            var bestScore = -1f
            for (p in 0 until count) {
                if (frame.valid[p] && frame.score[p] > bestScore) {
                    bestScore = frame.score[p]
                    seed = p
                }
            }
            if (seed >= 0) {
                dist[seed] = 0f
                labels[seed] = i
                queue.add(Node(seed, i, 0f))
            }
        }

        while (queue.isNotEmpty()) {
            val current = queue.poll() ?: break
            if (current.cost > dist[current.pixel]) continue
            val frame = projected[current.label]
            val gradMap = gradients[current.label]
            val p = current.pixel
            val x = p % width
            val y = p / width
            val neighbors = intArrayOf(
                y * width + if (x == 0) width - 1 else x - 1,
                y * width + if (x == width - 1) 0 else x + 1,
                max(0, y - 1) * width + x,
                min(height - 1, y + 1) * width + x,
            )
            for (n in neighbors) {
                if (n == p || !frame.valid[n]) continue
                val edgeActivity = 20.0f * disagreement[n] + 6.0f * gradMap[n]
                val step = (1.0f + 0.35f * (1f - frame.score[n])) / (1.0f + edgeActivity)
                val nextCost = current.cost + step
                if (nextCost < dist[n]) {
                    dist[n] = nextCost
                    labels[n] = current.label
                    queue.add(Node(n, current.label, nextCost))
                }
            }
        }

        // Fill any disconnected valid pixels with their highest-score frame.
        for (p in 0 until count) {
            if (labels[p] >= 0) continue
            var best = -1
            var bestScore = -1f
            for (i in projected.indices) {
                val frame = projected[i]
                if (frame.valid[p] && frame.score[p] > bestScore) {
                    best = i
                    bestScore = frame.score[p]
                }
            }
            labels[p] = best
        }
        return labels
    }

    private fun downsampleProjection(
        source: LowProjection,
        width: Int,
        height: Int,
        targetW: Int,
        targetH: Int,
    ): LowProjection {
        val count = targetW * targetH
        val pixels = IntArray(count)
        val valid = BooleanArray(count)
        val score = FloatArray(count) { -1f }
        for (ty in 0 until targetH) {
            val sy = min(height - 1, (ty * height + height / 2) / targetH)
            val sRow = sy * width
            val tRow = ty * targetW
            for (tx in 0 until targetW) {
                val sx = min(width - 1, (tx * width + width / 2) / targetW)
                val sp = sRow + sx
                val tp = tRow + tx
                if (source.valid[sp]) {
                    pixels[tp] = source.pixels[sp]
                    valid[tp] = true
                    score[tp] = source.score[sp]
                }
            }
        }
        return LowProjection(pixels, valid, score)
    }

    internal fun refineSeamLabels(
        projected: List<LowProjection>,
        labels: IntArray,
        width: Int,
        height: Int,
        iterations: Int,
    ) {
        val gradients = projected.map { computeGradientMap(it, width, height) }
        val candidates = IntArray(5)
        for (iter in 0 until iterations) {
            val reverse = iter % 2 == 1
            val yRange = if (reverse) (height - 1 downTo 0) else (0 until height)
            val xRange = if (reverse) (width - 1 downTo 0) else (0 until width)
            for (y in yRange) {
                val row = y * width
                val upRow = max(0, y - 1) * width
                val downRow = min(height - 1, y + 1) * width
                for (x in xRange) {
                    val p = row + x
                    val current = labels[p]
                    if (current < 0) continue
                    val p0 = row + if (x == 0) width - 1 else x - 1
                    val p1 = row + if (x == width - 1) 0 else x + 1
                    val p2 = upRow + x
                    val p3 = downRow + x
                    val n0 = labels[p0]
                    val n1 = labels[p1]
                    val n2 = labels[p2]
                    val n3 = labels[p3]
                    // Fast path: interior pixel whose 4 neighbors share the same label.
                    if (n0 == current && n1 == current && n2 == current && n3 == current) continue

                    var candidateCount = 0
                    fun addCandidate(id: Int) {
                        if (id < 0 || !projected[id].valid[p]) return
                        for (k in 0 until candidateCount) if (candidates[k] == id) return
                        candidates[candidateCount++] = id
                    }
                    addCandidate(current)
                    addCandidate(n0)
                    addCandidate(n1)
                    addCandidate(n2)
                    addCandidate(n3)
                    if (candidateCount <= 1) continue

                    var best = current
                    var bestCost = Float.POSITIVE_INFINITY
                    for (c in 0 until candidateCount) {
                        val i = candidates[c]
                        val frame = projected[i]
                        val gradI = gradients[i][p]
                        var cost = (1f - frame.score[p]) * .22f
                        fun neighborPenalty(neighborPixel: Int, n: Int) {
                            if (n >= 0 && n != i) {
                                val other = projected[n]
                                val diffP = if (other.valid[p]) colorDistance(frame.pixels[p], other.pixels[p]) else 0f
                                val diffQ = if (frame.valid[neighborPixel] && other.valid[neighborPixel]) {
                                    colorDistance(frame.pixels[neighborPixel], other.pixels[neighborPixel])
                                } else {
                                    diffP
                                }
                                val gradP = gradI + if (other.valid[p]) gradients[n][p] else 0f
                                val gradQ = (if (frame.valid[neighborPixel]) gradients[i][neighborPixel] else gradI) +
                                    if (other.valid[neighborPixel]) gradients[n][neighborPixel] else 0f
                                // Symmetric COLOR_GRAD edge cost across both endpoints (p, neighborPixel).
                                cost += .18f + (diffP + diffQ) * .70f + (gradP + gradQ) * .325f
                            }
                        }
                        neighborPenalty(p0, n0)
                        neighborPenalty(p1, n1)
                        neighborPenalty(p2, n2)
                        neighborPenalty(p3, n3)
                        if (cost < bestCost) {
                            bestCost = cost
                            best = i
                        }
                    }
                    labels[p] = best
                }
            }
        }
    }

    private fun computeGradientMap(frame: LowProjection, width: Int, height: Int): FloatArray {
        val grad = FloatArray(width * height)
        for (y in 0 until height) {
            val row = y * width
            val upRow = max(0, y - 1) * width
            val downRow = min(height - 1, y + 1) * width
            for (x in 0 until width) {
                val p = row + x
                if (!frame.valid[p]) continue
                val xl = row + if (x == 0) width - 1 else x - 1
                val xr = row + if (x == width - 1) 0 else x + 1
                val yu = upRow + x
                val yd = downRow + x
                val gx = if (frame.valid[xl] && frame.valid[xr]) {
                    abs(luminance(frame.pixels[xr]) - luminance(frame.pixels[xl]))
                } else 0.0
                val gy = if (frame.valid[yu] && frame.valid[yd]) {
                    abs(luminance(frame.pixels[yd]) - luminance(frame.pixels[yu]))
                } else 0.0
                grad[p] = ((gx + gy) / 510.0).toFloat().coerceIn(0f, 1f)
            }
        }
        return grad
    }

    private fun exposureGainsRgb(projected: List<LowProjection>, count: Int): List<RgbGain> {
        val lumaPairs = ArrayList<Triple<Int, Int, Double>>()
        val rPairs = ArrayList<Triple<Int, Int, Double>>()
        val gPairs = ArrayList<Triple<Int, Int, Double>>()
        val bPairs = ArrayList<Triple<Int, Int, Double>>()
        for (i in 0 until count) {
            val first = projected[i]
            for (j in i + 1 until count) {
                val second = projected[j]
                val lumaVals = ArrayList<Double>()
                val rVals = ArrayList<Double>()
                val gVals = ArrayList<Double>()
                val bVals = ArrayList<Double>()
                for (p in first.pixels.indices step 7) {
                    if (!first.valid[p] || !second.valid[p]) continue
                    val ca = first.pixels[p]
                    val cb = second.pixels[p]
                    val aSrgb = luminance(ca)
                    val bSrgb = luminance(cb)
                    if (aSrgb in 25.0..225.0 && bSrgb in 25.0..225.0) {
                        val aLin = linearLuminance(ca).coerceAtLeast(1e-5)
                        val bLin = linearLuminance(cb).coerceAtLeast(1e-5)
                        lumaVals += kotlin.math.ln(aLin / bLin)
                        val ar = SRGB_TO_LINEAR[(ca shr 16) and 0xff].toDouble().coerceAtLeast(1e-4)
                        val ag = SRGB_TO_LINEAR[(ca shr 8) and 0xff].toDouble().coerceAtLeast(1e-4)
                        val ab = SRGB_TO_LINEAR[ca and 0xff].toDouble().coerceAtLeast(1e-4)
                        val br = SRGB_TO_LINEAR[(cb shr 16) and 0xff].toDouble().coerceAtLeast(1e-4)
                        val bg = SRGB_TO_LINEAR[(cb shr 8) and 0xff].toDouble().coerceAtLeast(1e-4)
                        val bb = SRGB_TO_LINEAR[cb and 0xff].toDouble().coerceAtLeast(1e-4)
                        rVals += kotlin.math.ln(ar / br)
                        gVals += kotlin.math.ln(ag / bg)
                        bVals += kotlin.math.ln(ab / bb)
                    }
                }
                if (lumaVals.size >= 32) {
                    val mid = lumaVals.size / 2
                    lumaVals.sort(); rVals.sort(); gVals.sort(); bVals.sort()
                    lumaPairs += Triple(i, j, lumaVals[mid])
                    rPairs += Triple(i, j, rVals[mid])
                    gPairs += Triple(i, j, gVals[mid])
                    bPairs += Triple(i, j, bVals[mid])
                }
            }
        }
        val baseGains = solveGlobalExposureGains(count, lumaPairs)
        val rGains = solveGlobalExposureGains(count, rPairs)
        val gGains = solveGlobalExposureGains(count, gPairs)
        val bGains = solveGlobalExposureGains(count, bPairs)
        // Regulariza o desvio cromático de cada canal em torno do ganho de
        // luminância (±14%) para corrigir variações de AWB sem distorcer matizes.
        return List(count) { i ->
            val base = baseGains[i]
            val lo = (base * 0.86).coerceAtLeast(0.75)
            val hi = (base * 1.14).coerceAtMost(1.33)
            RgbGain(
                r = rGains[i].coerceIn(lo, hi),
                g = gGains[i].coerceIn(lo, hi),
                b = bGains[i].coerceIn(lo, hi),
            )
        }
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
        gains: List<RgbGain>,
        width: Int,
        height: Int,
        lowW: Int,
        lowH: Int,
        seamBand: SeamBand?,
        multiBandLow: Triple<FloatArray, FloatArray, FloatArray>? = null,
    ): Composed {
        val out = IntArray(width * height)
        val covered = BooleanArray(width * height)
        val secondary = if (seamBand != null) IntArray(width * height) else null
        val secondaryValid = if (seamBand != null) BooleanArray(width * height) else null
        val lonCos = DoubleArray(width) { cos(PI - 2.0 * PI * (it + .5) / width) }
        val lonSin = DoubleArray(width) { sin(PI - 2.0 * PI * (it + .5) / width) }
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
                    // Color-gated feathering: blend smoothly across matching surfaces
                    // (floor, walls, ceiling), but suppress transparency where parallax
                    // causes strong disagreement (monitors, keyboards, people) to avoid ghosting.
                    val diff = colorDistance(a, b)
                    val gate = ((0.22f - diff) / 0.14f).coerceIn(0f, 1f)
                    val effectiveW = w * gate
                    if (effectiveW <= 0f) continue
                    val inv = 1f - effectiveW
                    // Blending em espaço linear (sRGB -> linear -> sRGB) para evitar
                    // escurecimento artificial e desvios de saturação nas emendas.
                    val rLin = SRGB_TO_LINEAR[(a shr 16) and 0xff] * inv + SRGB_TO_LINEAR[(b shr 16) and 0xff] * effectiveW
                    val gLin = SRGB_TO_LINEAR[(a shr 8) and 0xff] * inv + SRGB_TO_LINEAR[(b shr 8) and 0xff] * effectiveW
                    val bLin = SRGB_TO_LINEAR[a and 0xff] * inv + SRGB_TO_LINEAR[b and 0xff] * effectiveW
                    out[p] = (0xff shl 24) or (linearToSrgbByte(rLin) shl 16) or (linearToSrgbByte(gLin) shl 8) or linearToSrgbByte(bLin)
                }
            }
        }
        // Revalidação igual à referência: labels podem perder pixels nas
        // bordas após o upsample. Só decodifica novamente se houver pixels
        // com label válido que ficaram descobertos (evita re-decodificar tudo
        // quando o único trecho descoberto é o nadir).
        var hasMissedLabeledPixels = false
        for (y in 0 until height) {
            val lowRow = min(lowH - 1, y * lowH / height) * lowW
            val outRow = y * width
            for (x in 0 until width) {
                if (!covered[outRow + x] && labels[lowRow + min(lowW - 1, x * lowW / width)] >= 0) {
                    hasMissedLabeledPixels = true
                    break
                }
            }
            if (hasMissedLabeledPixels) break
        }
        if (hasMissedLabeledPixels) {
            for ((i, frame) in frames.withIndex()) {
                var stillMissing = false
                for (y in 0 until height) {
                    val lowRow = min(lowH - 1, y * lowH / height) * lowW
                    val outRow = y * width
                    for (x in 0 until width) {
                        if (!covered[outRow + x] && labels[lowRow + min(lowW - 1, x * lowW / width)] >= 0) {
                            stillMissing = true
                            break
                        }
                    }
                    if (stillMissing) break
                }
                if (!stillMissing) break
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
        }
        // Recombinação Multi-Band (Burt & Adelson): preserva 100% da alta
        // frequência 4K e substitui apenas a iluminação de média/baixa
        // frequência pelo resultado suave da pirâmide Laplaciana.
        if (multiBandLow != null) {
            applyMultiBandLowFrequencyCorrection(
                pixels = out,
                covered = covered,
                width = width,
                height = height,
                lowW = lowW,
                lowH = lowH,
                multiBandLow = multiBandLow,
            )
        }
        return Composed(out, covered)
    }

    private fun applyMultiBandLowFrequencyCorrection(
        pixels: IntArray,
        covered: BooleanArray,
        width: Int,
        height: Int,
        lowW: Int,
        lowH: Int,
        multiBandLow: Triple<FloatArray, FloatArray, FloatArray>,
    ) {
        val lowCount = lowW * lowH
        val sumR = FloatArray(lowCount)
        val sumG = FloatArray(lowCount)
        val sumB = FloatArray(lowCount)
        val cnt = IntArray(lowCount)
        for (y in 0 until height) {
            val lowRow = min(lowH - 1, y * lowH / height) * lowW
            val outRow = y * width
            for (x in 0 until width) {
                val p = outRow + x
                if (!covered[p]) continue
                val lp = lowRow + min(lowW - 1, x * lowW / width)
                val c = pixels[p]
                sumR[lp] += SRGB_TO_LINEAR[(c shr 16) and 0xff]
                sumG[lp] += SRGB_TO_LINEAR[(c shr 8) and 0xff]
                sumB[lp] += SRGB_TO_LINEAR[c and 0xff]
                cnt[lp]++
            }
        }
        val (mbR, mbG, mbB) = multiBandLow
        // Correção fotométrica multiplicativa regularizada (Brown & Lowe, 2007):
        // diferenças de exposição em espaço linear são multiplicativas (I' = g*I),
        // evitando manchas cinzas lavadas ou pretas em regiões sombreadas.
        val eps = 0.02f
        val ratioR = FloatArray(lowCount) { 1f }
        val ratioG = FloatArray(lowCount) { 1f }
        val ratioB = FloatArray(lowCount) { 1f }
        for (lp in 0 until lowCount) {
            if (cnt[lp] > 0) {
                val inv = 1f / cnt[lp]
                val curR = sumR[lp] * inv
                val curG = sumG[lp] * inv
                val curB = sumB[lp] * inv
                ratioR[lp] = ((mbR[lp] + eps) / (curR + eps)).coerceIn(0.75f, 1.33f)
                ratioG[lp] = ((mbG[lp] + eps) / (curG + eps)).coerceIn(0.75f, 1.33f)
                ratioB[lp] = ((mbB[lp] + eps) / (curB + eps)).coerceIn(0.75f, 1.33f)
            }
        }
        // Suaviza o campo de ganho multiplicativo em baixa resolução para garantir
        // transição contínua (wrap horizontal 360°) antes de aplicar em 4K.
        val smoothR = SphereMultiBandBlender.upsample(
            SphereMultiBandBlender.downsample(ratioR, lowW, lowH, max(2, lowW / 2), max(2, lowH / 2)),
            max(2, lowW / 2),
            max(2, lowH / 2),
            lowW,
            lowH,
        )
        val smoothG = SphereMultiBandBlender.upsample(
            SphereMultiBandBlender.downsample(ratioG, lowW, lowH, max(2, lowW / 2), max(2, lowH / 2)),
            max(2, lowW / 2),
            max(2, lowH / 2),
            lowW,
            lowH,
        )
        val smoothB = SphereMultiBandBlender.upsample(
            SphereMultiBandBlender.downsample(ratioB, lowW, lowH, max(2, lowW / 2), max(2, lowH / 2)),
            max(2, lowW / 2),
            max(2, lowH / 2),
            lowW,
            lowH,
        )
        val scaleX = lowW.toFloat() / width.toFloat()
        val scaleY = lowH.toFloat() / height.toFloat()
        for (y in 0 until height) {
            val fy = ((y + 0.5f) * scaleY - 0.5f).coerceIn(0f, (lowH - 1).toFloat())
            val y0 = fy.toInt()
            val y1 = min(lowH - 1, y0 + 1)
            val wy = fy - y0
            val row0 = y0 * lowW
            val row1 = y1 * lowW
            val outRow = y * width
            for (x in 0 until width) {
                val p = outRow + x
                if (!covered[p]) continue
                var fx = (x + 0.5f) * scaleX - 0.5f
                if (fx < 0f) fx += lowW
                val x0 = fx.toInt() % lowW
                val x1 = (x0 + 1) % lowW
                val wx = fx - fx.toInt()
                val i00 = row0 + x0; val i10 = row0 + x1
                val i01 = row1 + x0; val i11 = row1 + x1
                val gR = (smoothR[i00] + (smoothR[i10] - smoothR[i00]) * wx) * (1f - wy) +
                    (smoothR[i01] + (smoothR[i11] - smoothR[i01]) * wx) * wy
                val gG = (smoothG[i00] + (smoothG[i10] - smoothG[i00]) * wx) * (1f - wy) +
                    (smoothG[i01] + (smoothG[i11] - smoothG[i01]) * wx) * wy
                val gB = (smoothB[i00] + (smoothB[i10] - smoothB[i00]) * wx) * (1f - wy) +
                    (smoothB[i01] + (smoothB[i11] - smoothB[i01]) * wx) * wy
                val c = pixels[p]
                val rOut = linearToSrgbByte(SRGB_TO_LINEAR[(c shr 16) and 0xff] * gR)
                val gOut = linearToSrgbByte(SRGB_TO_LINEAR[(c shr 8) and 0xff] * gG)
                val bOut = linearToSrgbByte(SRGB_TO_LINEAR[c and 0xff] * gB)
                pixels[p] = (0xff shl 24) or (rOut shl 16) or (gOut shl 8) or bOut
            }
        }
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
    private fun applyGain(color: Int, gain: RgbGain): Int {
        if (abs(gain.r - 1.0) < 1e-4 && abs(gain.g - 1.0) < 1e-4 && abs(gain.b - 1.0) < 1e-4) return color
        val r = linearToSrgbByte(SRGB_TO_LINEAR[(color shr 16) and 0xff] * gain.r.toFloat())
        val gr = linearToSrgbByte(SRGB_TO_LINEAR[(color shr 8) and 0xff] * gain.g.toFloat())
        val b = linearToSrgbByte(SRGB_TO_LINEAR[color and 0xff] * gain.b.toFloat())
        return (0xff shl 24) or (r shl 16) or (gr shl 8) or b
    }
    private fun linearLuminance(color: Int): Double =
        0.2126 * SRGB_TO_LINEAR[(color shr 16) and 0xff] +
            0.7152 * SRGB_TO_LINEAR[(color shr 8) and 0xff] +
            0.0722 * SRGB_TO_LINEAR[color and 0xff]
    private fun luminance(color: Int) =
        .299 * ((color shr 16) and 0xff) + .587 * ((color shr 8) and 0xff) + .114 * (color and 0xff)
    private fun colorDistance(a: Int, b: Int): Float {
        val dr = (((a shr 16) and 0xff) - ((b shr 16) and 0xff)).toDouble()
        val dg = (((a shr 8) and 0xff) - ((b shr 8) and 0xff)).toDouble()
        val db = ((a and 0xff) - (b and 0xff)).toDouble()
        return (sqrt(dr * dr + dg * dg + db * db) / 441.6729559).toFloat()
    }

    private fun intrinsics(
        session: JSONObject,
        calibration: JSONObject?,
        imageWidth: Int,
        imageHeight: Int,
        imageFile: File,
    ): K {
        val raw = calibration?.optJSONArray("intrinsicCalibration")
        if (raw == null || raw.length() < 4) {
            // Sensores CMOS têm pixels quadrados (fx == fy). Quando o preview
            // e o JPEG têm aspect ratios diferentes (ex.: preview 9:16 vs JPEG
            // 3:4), horizontalFov pode vir recortado enquanto verticalFov (lado
            // maior em retrato) permanece fiel ao sensor. Usar fy para ambos os
            // eixos evita distorção anisotrópica entre fotos vizinhas.
            val fy = imageHeight / (2 * kotlin.math.tan(Math.toRadians(session.getDouble("verticalFov") / 2)))
            val fxFromSession = imageWidth / (2 * kotlin.math.tan(Math.toRadians(session.getDouble("horizontalFov") / 2)))
            val fx = if (abs(fxFromSession - fy) / max(fy, 1.0) > 0.03) fy else fxFromSession
            return K(
                fx,
                fy,
                (imageWidth - 1) / 2.0,
                (imageHeight - 1) / 2.0,
            )
        }

        // Android Camera2: LENS_INTRINSIC_CALIBRATION (fx, fy, cx, cy) é definido
        // em pixels de PRE_CORRECTION_ACTIVE_ARRAY_SIZE / ACTIVE_ARRAY_SIZE, e não
        // na resolução do JPEG de saída (que pode ter binning/crop/downscale).
        var referenceWidth = 0
        var referenceHeight = 0
        val preCorrectionArray = calibration.optJSONArray("preCorrectionActiveArray")
        if (preCorrectionArray != null && preCorrectionArray.length() >= 4) {
            referenceWidth = preCorrectionArray.getInt(2) - preCorrectionArray.getInt(0)
            referenceHeight = preCorrectionArray.getInt(3) - preCorrectionArray.getInt(1)
        }
        if (referenceWidth <= 0 || referenceHeight <= 0) {
            val activeArray = calibration.optJSONArray("activeArray")
            if (activeArray != null && activeArray.length() >= 4) {
                referenceWidth = activeArray.getInt(2) - activeArray.getInt(0)
                referenceHeight = activeArray.getInt(3) - activeArray.getInt(1)
            }
        }
        if (referenceWidth <= 0 || referenceHeight <= 0) {
            referenceWidth = calibration.optInt("jpegWidth", 0)
            referenceHeight = calibration.optInt("jpegHeight", 0)
        }
        if (referenceWidth <= 0 || referenceHeight <= 0) {
            referenceWidth = imageWidth
            referenceHeight = imageHeight
        }

        var fx = raw.getDouble(0)
        var fy = raw.getDouble(1)
        var cx = raw.getDouble(2)
        var cy = raw.getDouble(3)

        val exifOrientation = ExifInterface(imageFile.path).getAttributeInt(
            ExifInterface.TAG_ORIENTATION,
            ExifInterface.ORIENTATION_NORMAL,
        )
        val rotated = imageWidth < imageHeight && referenceWidth > referenceHeight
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
        val imageAspect = imageWidth.toDouble() / imageHeight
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
        val scaleX = imageWidth.toDouble() / referenceWidth
        val scaleY = imageHeight.toDouble() / referenceHeight
        return K(fx * scaleX, fy * scaleY, cx * scaleX, cy * scaleY)
    }

    /** Lê as dimensões finais após inSampleSize + EXIF sem alocar o Bitmap. */
    private fun decodeOrientedSize(file: File): Pair<Int, Int> {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.path, bounds)
        require(bounds.outWidth > 0 && bounds.outHeight > 0) {
            "Não foi possível ler dimensões de ${file.path}"
        }
        val longEdge = max(bounds.outWidth, bounds.outHeight)
        var sampleSize = 1
        while (longEdge / (sampleSize * 2) >= MAX_DECODE_LONG_EDGE) {
            sampleSize *= 2
        }
        val sampledW = max(1, bounds.outWidth / sampleSize)
        val sampledH = max(1, bounds.outHeight / sampleSize)
        val exif = ExifInterface(file.path).getAttributeInt(
            ExifInterface.TAG_ORIENTATION,
            ExifInterface.ORIENTATION_NORMAL,
        )
        return when (exif) {
            ExifInterface.ORIENTATION_ROTATE_90,
            ExifInterface.ORIENTATION_ROTATE_270,
            ExifInterface.ORIENTATION_TRANSPOSE,
            ExifInterface.ORIENTATION_TRANSVERSE -> sampledH to sampledW
            else -> sampledW to sampledH
        }
    }
    private fun resolveFramePath(dir:File,raw:String):File { val direct=File(raw); if(direct.isFile)return direct; val byName=File(dir,direct.name); if(byName.isFile)return byName; return File(dir,raw) }
    private fun loadOrientedBitmap(file: File): Bitmap {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.path, bounds)
        val longEdge = max(bounds.outWidth, bounds.outHeight)
        var sampleSize = 1
        while (longEdge / (sampleSize * 2) >= MAX_DECODE_LONG_EDGE) {
            sampleSize *= 2
        }
        val options = BitmapFactory.Options().apply {
            inSampleSize = sampleSize
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        val source = BitmapFactory.decodeFile(file.path, options)
            ?: error("Não foi possível decodificar ${file.path}")
        val exif = ExifInterface(file.path)
        val m = Matrix()
        when (exif.getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)) {
            ExifInterface.ORIENTATION_ROTATE_90 -> m.postRotate(90f)
            ExifInterface.ORIENTATION_ROTATE_180 -> m.postRotate(180f)
            ExifInterface.ORIENTATION_ROTATE_270 -> m.postRotate(270f)
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> m.setScale(-1f, 1f)
            ExifInterface.ORIENTATION_FLIP_VERTICAL -> m.setScale(1f, -1f)
        }
        if (m.isIdentity) return source
        val out = Bitmap.createBitmap(source, 0, 0, source.width, source.height, m, true)
        if (out !== source) source.recycle()
        return out
    }
    private fun writeGpano(file:File,width:Int,height:Int){val xmp="<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\"><rdf:Description rdf:about=\"\" xmlns:GPano=\"http://ns.google.com/photos/1.0/panorama/\" GPano:UsePanoramaViewer=\"True\" GPano:ProjectionType=\"equirectangular\" GPano:FullPanoWidthPixels=\"$width\" GPano:FullPanoHeightPixels=\"$height\" GPano:CroppedAreaImageWidthPixels=\"$width\" GPano:CroppedAreaImageHeightPixels=\"$height\" GPano:CroppedAreaLeftPixels=\"0\" GPano:CroppedAreaTopPixels=\"0\" /></rdf:RDF></x:xmpmeta>".toByteArray();val payload="http://ns.adobe.com/xap/1.0/\u0000".toByteArray()+xmp;val bytes=file.readBytes();file.outputStream().use{it.write(byteArrayOf(0xff.toByte(),0xd8.toByte(),0xff.toByte(),0xe1.toByte()));it.write(byteArrayOf(((payload.size+2) shr 8).toByte(),(payload.size+2).toByte()));it.write(payload);it.write(bytes,2,bytes.size-2)} }

    data class Quaternion(val w:Double,val x:Double,val y:Double,val z:Double){fun normalized():Quaternion{val n=sqrt(w*w+x*x+y*y+z*z);return Quaternion(w/n,x/n,y/n,z/n)};fun conjugate()=Quaternion(w,-x,-y,-z);fun rotate(xv:Double,yv:Double,zv:Double):V{val tx=2*(y*zv-z*yv);val ty=2*(z*xv-x*zv);val tz=2*(x*yv-y*xv);return V(xv+w*tx+y*tz-z*ty,yv+w*ty+z*tx-x*tz,zv+w*tz+x*ty-y*tx)}}
    data class V(val x:Double,val y:Double,val z:Double)

    internal companion object {
        const val MAX_DECODE_LONG_EDGE = 2048

        private val SRGB_TO_LINEAR = FloatArray(256) { i ->
            val v = i / 255.0
            (if (v <= 0.04045) v / 12.92 else Math.pow((v + 0.055) / 1.055, 2.4)).toFloat()
        }

        private const val LINEAR_LUT_SIZE = 4096
        private val LINEAR_TO_SRGB = IntArray(LINEAR_LUT_SIZE + 1) { i ->
            val v = i.toDouble() / LINEAR_LUT_SIZE
            val s = if (v <= 0.0031308) 12.92 * v else 1.055 * Math.pow(v, 1.0 / 2.4) - 0.055
            (s * 255.0 + 0.5).toInt().coerceIn(0, 255)
        }

        private fun linearToSrgbByte(linear: Float): Int {
            val idx = (linear.coerceIn(0f, 1f) * LINEAR_LUT_SIZE + 0.5f).toInt().coerceIn(0, LINEAR_LUT_SIZE)
            return LINEAR_TO_SRGB[idx]
        }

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
            return DoubleArray(count) { exp(logGains[it] - median).coerceIn(0.75, 1.33) }
        }
    }
}
