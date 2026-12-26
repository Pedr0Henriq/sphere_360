package com.example.sphere_360

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.media.ExifInterface
import org.opencv.android.OpenCVLoader
import org.opencv.android.Utils
import org.opencv.core.Core
import org.opencv.core.Mat
import org.opencv.core.MatOfDMatch
import org.opencv.core.MatOfKeyPoint
import org.opencv.features2d.DescriptorMatcher
import org.opencv.features2d.ORB
import org.opencv.imgproc.Imgproc
import java.io.File
import kotlin.math.acos
import kotlin.math.cos
import kotlin.math.max
import kotlin.math.min
import kotlin.math.sin
import kotlin.math.sqrt

/** A/B switch for the geometric stage only. The default is deliberately safe. */
internal enum class SpherePoseRefinementMode {
    DISABLED,
    VISUAL_REFINEMENT;

    companion object {
        fun parse(value: String?): SpherePoseRefinementMode = when (
            value?.trim()?.uppercase()
        ) {
            VISUAL_REFINEMENT.name, "POSE_REFINEMENT_VISUAL" -> VISUAL_REFINEMENT
            else -> DISABLED
        }
    }
}

/**
 * Visual pose refinement isolated from the reference compositor.
 *
 * Coordinates intentionally match SphereReferencePanoramaGenerator: the JSON
 * quaternion is wxyz and maps camera vectors to world vectors; the renderer
 * uses its conjugate for world-to-camera projection and the optical axis is -Z.
 */
internal class SpherePoseRefiner(
    private val config: Config = Config(),
) {
    data class Config(
        val featureLongEdge: Int = 512,
        val maxFeatures: Int = 1500,
        val ratioTest: Float = .80f,
        val minMatches: Int = 16,
        val minInliers: Int = 12,
        val ransacThresholdDegrees: Double = 2.0,
        // maxSensorDeviationDegrees limita o desvio relativo por par;
        // maxCorrectionDegrees limita a correção acumulada ao longo do giro 360°
        // (drift de giroscópio/magnetômetro pode acumular 15–25° em meia volta).
        val maxSensorDeviationDegrees: Double = 18.0,
        val maxCorrectionDegrees: Double = 30.0,
        val minPairCoverageSamples: Int = 10,
        val maxEdgesPerFrame: Int = 5,
        val iterations: Int = 24,
        val sensorRegularization: Double = .01,
    )

    data class Intrinsics(val fx: Double, val fy: Double, val cx: Double, val cy: Double)
    data class InputFrame(val path: File, val quaternion: Quaternion, val intrinsics: Intrinsics)
    data class FrameReport(val index: Int, val correctionDegrees: Double, val matches: Int, val inliers: Int, val accepted: Boolean)
    data class Result(
        val quaternions: List<Quaternion>,
        val pairsEvaluated: Int,
        val pairsAccepted: Int,
        val matchesTotal: Int,
        val inliersTotal: Int,
        val reprojectionBeforePx: Double?,
        val reprojectionAfterPx: Double?,
        val frameReports: List<FrameReport>,
        val elapsedMs: Long,
        val status: String,
        val fallbackReason: String?,
        val strategy: String = "ORB_BRUTEFORCE_HAMMING_RATIO_RANSAC_JACOBI_LM_HUBER_BA",
    )

    fun refine(frames: List<InputFrame>, mode: SpherePoseRefinementMode): Result {
        val start = System.nanoTime()
        val original = frames.map { it.quaternion.normalized() }
        var pairsEvaluated = 0
        var pairsAccepted = 0
        var totalMatches = 0
        var totalInliers = 0
        var beforeError = 0.0
        var afterError = 0.0
        var errorCount = 0
        var lastReports: List<FrameReport> = original.indices.map { FrameReport(it, 0.0, 0, 0, false) }
        fun fallback(reason: String, status: String = "FALLBACK") = Result(
            original,
            pairsEvaluated,
            pairsAccepted,
            totalMatches,
            totalInliers,
            if (errorCount == 0) null else beforeError / errorCount,
            if (errorCount == 0) null else afterError / errorCount,
            lastReports,
            (System.nanoTime() - start) / 1_000_000,
            status,
            reason,
        )
        if (mode == SpherePoseRefinementMode.DISABLED) return fallback("mode_disabled", "DISABLED")
        if (frames.size < 2) return fallback("fewer_than_two_frames")
        if (!OpenCVLoader.initLocal()) return fallback("opencv_native_initialization_failed")

        val candidates = overlapCandidates(frames)
        pairsEvaluated = candidates.size
        if (candidates.isEmpty()) return fallback("no_geometric_overlap_pairs")
        val orb = ORB.create(config.maxFeatures, 1.2f, 8, 31, 0, 2, ORB.HARRIS_SCORE, 31, 20)
        val features = ArrayList<Features>(frames.size)
        try {
            frames.forEach { features += extract(it, orb) }
            val matcher = DescriptorMatcher.create(DescriptorMatcher.BRUTEFORCE_HAMMING)
            val edges = ArrayList<Edge>()
            val observations = ArrayList<Observation>()
            for ((i, j) in candidates) {
                val matches = match(features[i], features[j], matcher)
                totalMatches += matches.size
                if (matches.size < config.minMatches) continue
                val estimate = estimateRotation(
                    matches.map { features[i].bearings[it.first] },
                    matches.map { features[j].bearings[it.second] },
                    i * 1009 + j,
                ) ?: continue
                val sensorRelative = original[j].conjugate().multiply(original[i])
                if (angle(estimate.rotation, sensorRelative) > Math.toRadians(config.maxSensorDeviationDegrees)) continue
                if (estimate.inliers.size < config.minInliers) continue
                edges += Edge(i, j, estimate.rotation, estimate.inliers.size, matches.size)
                pairsAccepted = edges.size
                totalInliers += estimate.inliers.size
                estimate.inliers.forEach { k ->
                    val a = features[i].bearings[matches[k].first]
                    val b = features[j].bearings[matches[k].second]
                    beforeError += pixelError(a, b, sensorRelative, frames[i], frames[j])
                    observations += Observation(i, j, a, b)
                    errorCount++
                }
            }
            if (edges.isEmpty()) return fallback("no_pair_passed_match_inlier_or_sensor_consistency")
            // Warm-start por grafo de rotações seguido de Bundle Adjustment global
            // (Levenberg-Marquardt em so(3) com perda robusta de Huber, Brown & Lowe 2007).
            val warmStart = optimize(original, edges)
            val refined = bundleAdjust(original, warmStart, observations)
            observations.forEach { observation ->
                val relative = refined[observation.to].conjugate().multiply(refined[observation.from])
                afterError += pixelError(
                    observation.fromBearing,
                    observation.toBearing,
                    relative,
                    frames[observation.from],
                    frames[observation.to],
                )
            }
            val reports = refined.indices.map { index ->
                val correction = Math.toDegrees(angle(refined[index], original[index]))
                FrameReport(index, correction, edges.filter { it.from == index || it.to == index }.sumOf { it.matches }, edges.filter { it.from == index || it.to == index }.sumOf { it.weight }, correction <= config.maxCorrectionDegrees)
            }
            lastReports = reports
            if (errorCount == 0 || afterError > beforeError * .995) {
                return fallback("global_reprojection_error_did_not_improve")
            }
            if (reports.any { !it.accepted } || refined.indices.any { index ->
                    angle(refined[index], original[index]) > Math.toRadians(config.maxCorrectionDegrees)
                }) {
                return fallback("rotation_correction_exceeded_configured_limit")
            }
            return Result(
                refined, candidates.size, edges.size, totalMatches, totalInliers,
                if (errorCount == 0) null else beforeError / errorCount,
                if (errorCount == 0) null else afterError / errorCount,
                reports, (System.nanoTime() - start) / 1_000_000, "SUCCESS", null,
            )
        } catch (t: Throwable) {
            return fallback("exception:${t.javaClass.simpleName}:${t.message ?: "unknown"}")
        } finally {
            features.forEach { it.release() }
            orb.clear()
        }
    }

    // Kept separate so tests can exercise the graph acceptance without images.
    internal fun optimizeForTest(original: List<Quaternion>, edges: List<RelativeConstraint>): List<Quaternion> =
        optimize(original, edges.map { Edge(it.from, it.to, it.rotation, it.weight) })

    internal fun bundleAdjustForTest(
        original: List<Quaternion>,
        observations: List<RayObservation>,
    ): List<Quaternion> = bundleAdjust(
        original = original,
        initial = original,
        observations = observations.map { Observation(it.from, it.to, it.fromBearing, it.toBearing) },
    )

    internal fun estimateRotationForTest(from: List<Vec>, to: List<Vec>, seed: Int = 7): Pair<Quaternion, Int>? =
        estimateRotation(from, to, seed)?.let { it.rotation to it.inliers.size }

    internal fun angleForTest(a: Quaternion, b: Quaternion): Double = Math.toDegrees(angle(a, b))

    data class RelativeConstraint(val from: Int, val to: Int, val rotation: Quaternion, val weight: Int = 1)
    internal data class RayObservation(val from: Int, val to: Int, val fromBearing: Vec, val toBearing: Vec)

    private data class Features(val bearings: List<Vec>, val descriptors: Mat, val meanLuma: Double) {
        fun release() = descriptors.release()
    }
    private data class Edge(val from: Int, val to: Int, val rotation: Quaternion, val weight: Int, val matches: Int = weight)
    private data class Estimate(val rotation: Quaternion, val inliers: List<Int>)
    private data class Observation(
        val from: Int,
        val to: Int,
        val fromBearing: Vec,
        val toBearing: Vec,
        val weight: Double = 1.0,
    )

    private fun extract(frame: InputFrame, orb: ORB): Features {
        val bitmap = oriented(frame.path)
        val small = Bitmap.createScaledBitmap(bitmap, max(2, bitmap.width * config.featureLongEdge / max(bitmap.width, bitmap.height)), max(2, bitmap.height * config.featureLongEdge / max(bitmap.width, bitmap.height)), true)
        val mat = Mat(); val gray = Mat(); val keypoints = MatOfKeyPoint(); val descriptors = Mat()
        try {
            Utils.bitmapToMat(small, mat)
            Imgproc.cvtColor(mat, gray, Imgproc.COLOR_RGBA2GRAY)
            orb.detectAndCompute(gray, Mat(), keypoints, descriptors)
            val sx = bitmap.width.toDouble() / small.width; val sy = bitmap.height.toDouble() / small.height
            val bearings = keypoints.toArray().map { kp ->
                val u = kp.pt.x * sx; val v = kp.pt.y * sy
                val x = (u - frame.intrinsics.cx) / frame.intrinsics.fx
                val y = -(v - frame.intrinsics.cy) / frame.intrinsics.fy
                // Sphere360's renderer uses the rear-camera optical axis -Z:
                // u=cx+fx*x/-z and v=cy-fy*y/-z. The reference app uses +Z,
                // so its bearing sign must not be copied here.
                Vec(x, y, -1.0).normalized()
            }
            return Features(bearings, descriptors.clone(), Core.mean(gray).`val`[0])
        } finally {
            bitmap.recycle(); small.recycle(); mat.release(); gray.release(); keypoints.release(); descriptors.release()
        }
    }

    private fun match(a: Features, b: Features, matcher: DescriptorMatcher): List<Pair<Int, Int>> {
        if (a.descriptors.empty() || b.descriptors.empty()) return emptyList()
        val knn = ArrayList<MatOfDMatch>()
        try {
            matcher.knnMatch(a.descriptors, b.descriptors, knn, 2)
            return knn.mapNotNull { m -> m.toArray().takeIf { it.size >= 2 }?.let { if (it[0].distance < config.ratioTest * it[1].distance) it[0].queryIdx to it[0].trainIdx else null } }
        } finally { knn.forEach { it.release() } }
    }

    /** Coverage is measured by projected spherical samples, not center angle. */
    private fun overlapCandidates(frames: List<InputFrame>): List<Pair<Int, Int>> {
        val counts = Array(frames.size) { IntArray(frames.size) }
        for (y in 0 until 36) for (x in 0 until 72) {
            val lon = 2.0 * Math.PI * (x + .5) / 72 - Math.PI; val lat = Math.PI / 2 - Math.PI * (y + .5) / 36
            val d = Vec(cos(lat) * cos(lon), cos(lat) * sin(lon), sin(lat))
            val valid = frames.indices.filter { projects(frames[it], d) }
            for (a in valid.indices) for (b in a + 1 until valid.size) counts[valid[a]][valid[b]]++
        }
        return buildList {
            for (i in frames.indices) {
                val neighbours = frames.indices.filter { it > i && counts[i][it] >= config.minPairCoverageSamples }.sortedByDescending { counts[i][it] }.take(config.maxEdgesPerFrame)
                neighbours.forEach { add(i to it) }
            }
        }
    }

    private fun projects(frame: InputFrame, world: Vec): Boolean {
        val local = frame.quaternion.conjugate().rotate(world)
        if (-local.z <= 1e-6) return false
        val u = frame.intrinsics.cx + frame.intrinsics.fx * local.x / -local.z
        val v = frame.intrinsics.cy - frame.intrinsics.fy * local.y / -local.z
        return u in 0.0..(frame.intrinsics.cx * 2.0) && v in 0.0..(frame.intrinsics.cy * 2.0)
    }

    private fun estimateRotation(from: List<Vec>, to: List<Vec>, seed: Int): Estimate? {
        if (from.size != to.size || from.size < 3) return null
        val random = java.util.Random(seed.toLong()); var best: Quaternion? = null; var bestInliers = emptyList<Int>()
        repeat(240) {
            val chosen = IntArray(3) { random.nextInt(from.size) }.toSet()
            if (chosen.size < 3) return@repeat
            val candidate = wahba(chosen.map { from[it] }, chosen.map { to[it] })
            val inliers = from.indices.filter { angularResidual(candidate.rotate(from[it]), to[it]) <= Math.toRadians(config.ransacThresholdDegrees) }
            if (inliers.size > bestInliers.size) { best = candidate; bestInliers = inliers }
        }
        val q = best ?: return null
        if (bestInliers.size < config.minInliers) return null
        return Estimate(wahba(bestInliers.map { from[it] }, bestInliers.map { to[it] }), bestInliers)
    }

    /**
     * Método exato de Horn/Davenport (Jacobi 4×4 na matriz simétrica N) para a
     * rotação própria que mapeia `from` → `to`. Converge à precisão de máquina
     * para qualquer ângulo (inclusive perto de 180°) e FOV estreito.
     */
    private fun wahba(from: List<Vec>, to: List<Vec>): Quaternion {
        val s = Array(3) { DoubleArray(3) }
        from.indices.forEach { i ->
            val a = from[i]; val b = to[i]
            s[0][0] += b.x*a.x; s[0][1] += b.x*a.y; s[0][2] += b.x*a.z
            s[1][0] += b.y*a.x; s[1][1] += b.y*a.y; s[1][2] += b.y*a.z
            s[2][0] += b.z*a.x; s[2][1] += b.z*a.y; s[2][2] += b.z*a.z
        }
        val tr = s[0][0] + s[1][1] + s[2][2]
        // Com S = sum(b * a^T), o termo linear de b^T (2 w (v x a)) é 2 w v^T (a x b):
        // (a x b)_x = s[2][1] - s[1][2], (a x b)_y = s[0][2] - s[2][0], (a x b)_z = s[1][0] - s[0][1].
        val z0 = s[2][1] - s[1][2]
        val z1 = s[0][2] - s[2][0]
        val z2 = s[1][0] - s[0][1]
        val a = arrayOf(
            doubleArrayOf(tr, z0, z1, z2),
            doubleArrayOf(z0, s[0][0] - s[1][1] - s[2][2], s[0][1] + s[1][0], s[0][2] + s[2][0]),
            doubleArrayOf(z1, s[0][1] + s[1][0], -s[0][0] + s[1][1] - s[2][2], s[1][2] + s[2][1]),
            doubleArrayOf(z2, s[0][2] + s[2][0], s[1][2] + s[2][1], -s[0][0] - s[1][1] + s[2][2]),
        )
        // Autovetores acumulados em v (inicialmente identidade 4×4).
        val v = Array(4) { r -> DoubleArray(4) { c -> if (r == c) 1.0 else 0.0 } }
        repeat(24) {
            var p = 0; var q = 1
            var maxOff = kotlin.math.abs(a[0][1])
            for (i in 0 until 4) {
                for (j in i + 1 until 4) {
                    val mag = kotlin.math.abs(a[i][j])
                    if (mag > maxOff) { maxOff = mag; p = i; q = j }
                }
            }
            if (maxOff < 1e-12) return@repeat
            val app = a[p][p]; val aqq = a[q][q]; val apq = a[p][q]
            val tau = (aqq - app) / (2.0 * apq)
            val t = if (tau >= 0.0) 1.0 / (tau + sqrt(1.0 + tau * tau)) else -1.0 / (-tau + sqrt(1.0 + tau * tau))
            val c = 1.0 / sqrt(1.0 + t * t)
            val sn = t * c
            a[p][p] = app - t * apq
            a[q][q] = aqq + t * apq
            a[p][q] = 0.0; a[q][p] = 0.0
            for (k in 0 until 4) {
                if (k != p && k != q) {
                    val akp = a[k][p]; val akq = a[k][q]
                    a[k][p] = c * akp - sn * akq; a[p][k] = a[k][p]
                    a[k][q] = sn * akp + c * akq; a[q][k] = a[k][q]
                }
                val vkp = v[k][p]; val vkq = v[k][q]
                v[k][p] = c * vkp - sn * vkq
                v[k][q] = sn * vkp + c * vkq
            }
        }
        var bestCol = 0
        for (c in 1 until 4) if (a[c][c] > a[bestCol][bestCol]) bestCol = c
        return Quaternion(v[0][bestCol], v[1][bestCol], v[2][bestCol], v[3][bestCol]).normalized()
    }

    private fun optimize(original: List<Quaternion>, edges: List<Edge>): List<Quaternion> {
        if (original.isEmpty() || edges.isEmpty()) return original.map { it.normalized() }
        // Identifica componentes conectados e ancora o nó de menor índice de cada
        // componente para evitar deriva global (gauge freedom) em subgrafos desconexos.
        val parent = IntArray(original.size) { it }
        fun find(x: Int): Int {
            var r = x
            while (parent[r] != r) { parent[r] = parent[parent[r]]; r = parent[r] }
            return r
        }
        edges.forEach { e ->
            val ra = find(e.from); val rb = find(e.to)
            if (ra != rb) {
                if (ra < rb) parent[rb] = ra else parent[ra] = rb
            }
        }
        val anchors = BooleanArray(original.size)
        for (i in original.indices) anchors[find(i)] = true

        val q = original.toMutableList()
        repeat(config.iterations) {
            edges.forEach { e ->
                val targetTo = q[e.from].multiply(e.rotation.conjugate())
                val alpha = (e.weight / (e.weight + 12.0)).coerceIn(.15, .75)
                if (!anchors[e.to]) q[e.to] = Quaternion.slerp(q[e.to], targetTo, alpha)
                if (!anchors[e.from]) {
                    val targetFrom = q[e.to].multiply(e.rotation)
                    q[e.from] = Quaternion.slerp(q[e.from], targetFrom, alpha)
                }
            }
            for (i in q.indices) {
                if (anchors[i]) {
                    q[i] = original[i]
                } else {
                    q[i] = Quaternion.slerp(q[i], original[i], config.sensorRegularization)
                }
            }
        }
        return q.map { it.normalized() }
    }

    /**
     * Bundle Adjustment global de rotações em SO(3) (Brown & Lowe, 2007;
     * Szeliski, 2006): minimiza a soma robusta de Huber sobre o erro de raio
     * unitário r = R_i a - R_j b com Levenberg-Marquardt e solver exato de
     * Cholesky, ancorando o menor índice de cada componente conectado.
     */
    private fun bundleAdjust(
        original: List<Quaternion>,
        initial: List<Quaternion>,
        observations: List<Observation>,
        maxIterations: Int = 20,
        huberDelta: Double = 0.015,
        gravityPriorWeight: Double = 0.25,
        yawPriorWeight: Double = 0.02,
    ): List<Quaternion> {
        val n = original.size
        if (n < 2 || observations.isEmpty()) return initial.map { it.normalized() }

        // Identifica componentes conectados pelas observações visuais.
        val parent = IntArray(n) { it }
        fun find(x: Int): Int {
            var r = x
            while (parent[r] != r) { parent[r] = parent[parent[r]]; r = parent[r] }
            return r
        }
        val degree = IntArray(n)
        observations.forEach { obs ->
            degree[obs.from]++; degree[obs.to]++
            val ra = find(obs.from); val rb = find(obs.to)
            if (ra != rb) {
                if (ra < rb) parent[rb] = ra else parent[ra] = rb
            }
        }

        // Conecta frames sem textura (ex.: teto liso, degree == 0) ou componentes
        // desconexos usando fatores relativos fracos do IMU (ΔR_imu = R_j^T R_i),
        // evitando rasgos geométricos entre frames otimizados e não otimizados.
        val allObservations = ArrayList<Observation>(observations.size + n * 2)
        allObservations.addAll(observations)
        val imuBasis = arrayOf(Vec(0.0, 0.0, -1.0), Vec(0.0, 1.0, 0.0))
        val imuBridgeWeight = 0.08
        for (i in 1 until n) {
            val ra = find(i - 1); val rb = find(i)
            if (ra != rb) {
                val rel = original[i].conjugate().multiply(original[i - 1])
                for (a in imuBasis) {
                    val b = rel.rotate(a)
                    allObservations += Observation(i - 1, i, a, b, imuBridgeWeight)
                }
                degree[i - 1]++; degree[i]++
                if (ra < rb) parent[rb] = ra else parent[ra] = rb
            }
        }

        val anchors = BooleanArray(n)
        for (i in 0 until n) anchors[find(i)] = true

        // Mapeia cada frame livre para índice 0..(numFree-1) no vetor de estado 3*numFree.
        val varIdx = IntArray(n) { -1 }
        var numFree = 0
        for (i in 0 until n) {
            if (!anchors[i] && degree[i] > 0) varIdx[i] = numFree++
        }
        if (numFree == 0) return initial.map { it.normalized() }
        val dim = numFree * 3

        fun huberCost(e: Double): Double =
            if (e <= huberDelta) 0.5 * e * e else huberDelta * (e - 0.5 * huberDelta)

        fun totalCost(poses: List<Quaternion>): Double {
            var cost = 0.0
            for (obs in allObservations) {
                val u = poses[obs.from].rotate(obs.fromBearing)
                val v = poses[obs.to].rotate(obs.toBearing)
                val rx = u.x - v.x; val ry = u.y - v.y; val rz = u.z - v.z
                cost += obs.weight * huberCost(sqrt(rx * rx + ry * ry + rz * rz))
            }
            if (gravityPriorWeight > 0.0 || yawPriorWeight > 0.0) {
                for (i in 0 until n) {
                    if (varIdx[i] < 0) continue
                    val p = logRotation(poses[i].multiply(original[i].conjugate()))
                    cost += 0.5 * (gravityPriorWeight * (p.x * p.x + p.y * p.y) + yawPriorWeight * p.z * p.z)
                }
            }
            return cost
        }

        val current = initial.map { it.normalized() }.toMutableList()
        var currentCost = totalCost(current)
        var lambda = 1e-3

        val hMat = Array(dim) { DoubleArray(dim) }
        val gVec = DoubleArray(dim)

        // Adiciona bloco 3x3: A^T * B * w em hMat[rowBase..+2][colBase..+2] onde
        // skew(a) = [[0, -az, ay], [az, 0, -ax], [-ay, ax, 0]].
        fun addJtJ(baseR: Int, baseC: Int, a: Vec, b: Vec, w: Double) {
            // (-skew(a))^T * (-skew(b)) = skew(a)^T * skew(b) = (a.b)I - b*a^T
            val dot = a.x * b.x + a.y * b.y + a.z * b.z
            hMat[baseR][baseC] += w * (dot - b.x * a.x)
            hMat[baseR][baseC + 1] += w * (-b.x * a.y)
            hMat[baseR][baseC + 2] += w * (-b.x * a.z)
            hMat[baseR + 1][baseC] += w * (-b.y * a.x)
            hMat[baseR + 1][baseC + 1] += w * (dot - b.y * a.y)
            hMat[baseR + 1][baseC + 2] += w * (-b.y * a.z)
            hMat[baseR + 2][baseC] += w * (-b.z * a.x)
            hMat[baseR + 2][baseC + 1] += w * (-b.z * a.y)
            hMat[baseR + 2][baseC + 2] += w * (dot - b.z * a.z)
        }

        for (iter in 0 until maxIterations) {
            for (r in 0 until dim) {
                hMat[r].fill(0.0)
                gVec[r] = 0.0
            }

            for (obs in allObservations) {
                val vi = varIdx[obs.from]
                val vj = varIdx[obs.to]
                if (vi < 0 && vj < 0) continue

                val u = current[obs.from].rotate(obs.fromBearing)
                val v = current[obs.to].rotate(obs.toBearing)
                val rx = u.x - v.x; val ry = u.y - v.y; val rz = u.z - v.z
                val err = sqrt(rx * rx + ry * ry + rz * rz)
                val w = obs.weight * if (err <= huberDelta) 1.0 else huberDelta / err

                // r = u - v; J_i = -skew(u), J_j = +skew(v)
                // (-J_i^T r) = (skew(u)^T r) = (r x u); note: skew(u)^T r = -u x r = r x u
                if (vi >= 0) {
                    val bi = vi * 3
                    addJtJ(bi, bi, u, u, w)
                    // -J_i^T r = +skew(u)^T r = - (u x r) = r x u
                    gVec[bi] += w * (ry * u.z - rz * u.y)
                    gVec[bi + 1] += w * (rz * u.x - rx * u.z)
                    gVec[bi + 2] += w * (rx * u.y - ry * u.x)
                }
                if (vj >= 0) {
                    val bj = vj * 3
                    addJtJ(bj, bj, v, v, w)
                    // -J_j^T r = -skew(v)^T r = v x r
                    gVec[bj] += w * (v.y * rz - v.z * ry)
                    gVec[bj + 1] += w * (v.z * rx - v.x * rz)
                    gVec[bj + 2] += w * (v.x * ry - v.y * rx)
                }
                if (vi >= 0 && vj >= 0) {
                    val bi = vi * 3
                    val bj = vj * 3
                    // J_i^T J_j = (-skew(u))^T (skew(v)) = -(skew(u)^T skew(v))
                    addJtJ(bi, bj, u, v, -w)
                    addJtJ(bj, bi, v, u, -w)
                }
            }

            if (gravityPriorWeight > 0.0 || yawPriorWeight > 0.0) {
                for (i in 0 until n) {
                    val vi = varIdx[i]
                    if (vi < 0) continue
                    val b = vi * 3
                    val p = logRotation(current[i].multiply(original[i].conjugate()))
                    // Prior anisotrópico: o acelerômetro mede a gravidade (eixos X/Y
                    // do mundo = pitch/roll) com alta precisão, evitando que paralaxe
                    // de paredes próximas entorte verticais; o eixo Z (yaw) permanece
                    // mais livre para corrigir deriva do giroscópio e fechar o loop 360°.
                    hMat[b][b] += gravityPriorWeight
                    hMat[b + 1][b + 1] += gravityPriorWeight
                    hMat[b + 2][b + 2] += yawPriorWeight
                    gVec[b] -= gravityPriorWeight * p.x
                    gVec[b + 1] -= gravityPriorWeight * p.y
                    gVec[b + 2] -= yawPriorWeight * p.z
                }
            }

            var accepted = false
            var maxStep = 0.0
            for (trial in 0 until 6) {
                val damped = Array(dim) { r ->
                    DoubleArray(dim) { c ->
                        if (r == c) hMat[r][c] * (1.0 + lambda) + 1e-6 else hMat[r][c]
                    }
                }
                val step = solveCholesky(damped, gVec)
                if (step == null) {
                    lambda = min(lambda * 10.0, 1e6)
                    continue
                }
                maxStep = step.maxOfOrNull { kotlin.math.abs(it) } ?: 0.0
                val candidate = current.toMutableList()
                for (i in 0 until n) {
                    val vi = varIdx[i]
                    if (vi < 0) continue
                    val b = vi * 3
                    val delta = expRotation(step[b], step[b + 1], step[b + 2])
                    candidate[i] = delta.multiply(current[i])
                }
                val candCost = totalCost(candidate)
                if (candCost < currentCost) {
                    for (i in 0 until n) current[i] = candidate[i]
                    currentCost = candCost
                    lambda = max(lambda / 3.0, 1e-7)
                    accepted = true
                    break
                } else {
                    lambda = min(lambda * 5.0, 1e6)
                }
            }
            if (!accepted || maxStep < 1e-6) break
        }
        return current.map { it.normalized() }
    }

    private fun expRotation(wx: Double, wy: Double, wz: Double): Quaternion {
        val theta = sqrt(wx * wx + wy * wy + wz * wz)
        if (theta < 1e-10) return Quaternion(1.0, 0.5 * wx, 0.5 * wy, 0.5 * wz).normalized()
        val half = 0.5 * theta
        val s = sin(half) / theta
        return Quaternion(cos(half), wx * s, wy * s, wz * s).normalized()
    }

    private fun logRotation(qInput: Quaternion): Vec {
        val q = if (qInput.w < 0.0) Quaternion(-qInput.w, -qInput.x, -qInput.y, -qInput.z) else qInput
        val vNorm = sqrt(q.x * q.x + q.y * q.y + q.z * q.z)
        if (vNorm < 1e-10) return Vec(2.0 * q.x, 2.0 * q.y, 2.0 * q.z)
        val scale = 2.0 * kotlin.math.atan2(vNorm, q.w) / vNorm
        return Vec(q.x * scale, q.y * scale, q.z * scale)
    }

    /** Solver exato via decomposição de Cholesky (L L^T x = b) para matriz SPD. */
    private fun solveCholesky(a: Array<DoubleArray>, b: DoubleArray): DoubleArray? {
        val n = b.size
        val l = Array(n) { DoubleArray(n) }
        for (i in 0 until n) {
            for (j in 0..i) {
                var sum = a[i][j]
                for (k in 0 until j) sum -= l[i][k] * l[j][k]
                if (i == j) {
                    if (sum <= 1e-14 || !sum.isFinite()) return null
                    l[i][j] = sqrt(sum)
                } else {
                    l[i][j] = sum / l[j][j]
                }
            }
        }
        val y = DoubleArray(n)
        for (i in 0 until n) {
            var sum = b[i]
            for (k in 0 until i) sum -= l[i][k] * y[k]
            y[i] = sum / l[i][i]
        }
        val x = DoubleArray(n)
        for (i in n - 1 downTo 0) {
            var sum = y[i]
            for (k in i + 1 until n) sum -= l[k][i] * x[k]
            x[i] = sum / l[i][i]
        }
        return x
    }

    private fun pixelError(a: Vec, b: Vec, rotation: Quaternion, fa: InputFrame, fb: InputFrame): Double =
        Math.toDegrees(angularResidual(rotation.rotate(a), b)) * (fa.intrinsics.fx + fb.intrinsics.fx) / 2.0 * Math.PI / 180.0

    private fun angularResidual(a: Vec, b: Vec) = acos(a.normalized().dot(b.normalized()).coerceIn(-1.0, 1.0))
    private fun angle(a: Quaternion, b: Quaternion): Double {
        val dot = (a.w*b.w + a.x*b.x + a.y*b.y + a.z*b.z).let { kotlin.math.abs(it) }.coerceIn(-1.0, 1.0)
        return 2.0 * acos(dot)
    }
    private fun normalize(v: DoubleArray): DoubleArray { val n = sqrt(v.sumOf { it * it }); return v.map { it / n }.toDoubleArray() }

    internal data class Vec(val x: Double, val y: Double, val z: Double) {
        fun normalized(): Vec { val n = sqrt(x*x+y*y+z*z); return Vec(x/n,y/n,z/n) }
        fun dot(o: Vec) = x*o.x+y*o.y+z*o.z
    }

    internal data class Quaternion(val w: Double, val x: Double, val y: Double, val z: Double) {
        fun normalized(): Quaternion { val n=sqrt(w*w+x*x+y*y+z*z); return Quaternion(w/n,x/n,y/n,z/n) }
        fun conjugate() = Quaternion(w,-x,-y,-z)
        fun multiply(o: Quaternion) = Quaternion(w*o.w-x*o.x-y*o.y-z*o.z,w*o.x+x*o.w+y*o.z-z*o.y,w*o.y-x*o.z+y*o.w+z*o.x,w*o.z+x*o.y-y*o.x+z*o.w).normalized()
        fun rotate(v: Vec): Vec { val t=Vec(2*(y*v.z-z*v.y),2*(z*v.x-x*v.z),2*(x*v.y-y*v.x)); return Vec(v.x+w*t.x+y*t.z-z*t.y,v.y+w*t.y+z*t.x-x*t.z,v.z+w*t.z+x*t.y-y*t.x) }
        companion object {
            fun slerp(a: Quaternion, b: Quaternion, t: Double): Quaternion { var q=b; var d=a.w*b.w+a.x*b.x+a.y*b.y+a.z*b.z; if(d<0){q=Quaternion(-b.w,-b.x,-b.y,-b.z);d=-d}; if(d>.9995)return Quaternion(a.w+(q.w-a.w)*t,a.x+(q.x-a.x)*t,a.y+(q.y-a.y)*t,a.z+(q.z-a.z)*t).normalized(); val th=acos(d); val s=sin(th); return Quaternion((a.w*sin((1-t)*th)+q.w*sin(t*th))/s,(a.x*sin((1-t)*th)+q.x*sin(t*th))/s,(a.y*sin((1-t)*th)+q.y*sin(t*th))/s,(a.z*sin((1-t)*th)+q.z*sin(t*th))/s) }
        }
    }

    private fun oriented(file: File): Bitmap {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.path, bounds)
        val longEdge = max(bounds.outWidth, bounds.outHeight)
        var sampleSize = 1
        while (longEdge / (sampleSize * 2) >= SphereReferencePanoramaGenerator.MAX_DECODE_LONG_EDGE) {
            sampleSize *= 2
        }
        val source = BitmapFactory.decodeFile(
            file.path,
            BitmapFactory.Options().apply { inSampleSize = sampleSize },
        ) ?: error("decode failed: ${file.path}")
        val exif = ExifInterface(file.path)
        val m = Matrix()
        when (exif.getAttributeInt(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL)) {
            ExifInterface.ORIENTATION_ROTATE_90 -> m.postRotate(90f)
            ExifInterface.ORIENTATION_ROTATE_180 -> m.postRotate(180f)
            ExifInterface.ORIENTATION_ROTATE_270 -> m.postRotate(270f)
        }
        if (m.isIdentity) return source
        val out = Bitmap.createBitmap(source, 0, 0, source.width, source.height, m, true)
        if (out !== source) source.recycle()
        return out
    }
}
