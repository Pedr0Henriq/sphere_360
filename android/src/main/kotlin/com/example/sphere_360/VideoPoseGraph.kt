package com.example.sphere_360

import com.example.sphere_360.SpherePoseRefiner.Quaternion
import com.example.sphere_360.SpherePoseRefiner.RelativeConstraint
import com.example.sphere_360.SpherePoseRefiner.Vec
import org.opencv.core.CvType
import org.opencv.core.Mat
import org.opencv.core.MatOfByte
import org.opencv.core.MatOfDMatch
import org.opencv.core.MatOfFloat
import org.opencv.core.MatOfKeyPoint
import org.opencv.core.MatOfPoint
import org.opencv.core.MatOfPoint2f
import org.opencv.core.Size
import org.opencv.core.Point
import org.opencv.features2d.DescriptorMatcher
import org.opencv.features2d.ORB
import org.opencv.imgproc.Imgproc
import org.opencv.video.Video
import kotlin.math.abs
import kotlin.math.acos
import kotlin.math.asin
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.hypot

/** Calibrated rotation constraints from consecutive luma frames and revisited regions. */
internal class VideoPoseGraph(
    private val intrinsics: SpherePoseRefiner.Intrinsics,
    sensorOrientation: Int,
    private val ringPitches: List<Double>,
) : AutoCloseable {
    private data class Node(val pts: Long, val pose: Quaternion, val forward: Vec, val heading: Double, val ring: Int)
    private data class Features(val node: Int, val points: Array<Point>, val descriptors: Mat,
                                val lowPoints: Array<Point>, val lowDescriptors: Mat) {
        fun release() { descriptors.release(); lowDescriptors.release() }
    }
    private data class Edge(val constraint: RelativeConstraint, val kind: String, val bearings: List<Pair<Vec, Vec>>,
                            val matchCount: Int, val inlierCount: Int, val occupiedCells: Int, val inertialDivergence: Double, val sourceWidth: Int)

    private val refiner = SpherePoseRefiner(SpherePoseRefiner.Config(iterations = 28, sensorRegularization = .07, ransacIterations = 72))
    private val nodes = ArrayList<Node>()
    private val edges = ArrayList<Edge>()
    private val landmarks = ArrayList<Features>()
    private val orb = ORB.create(1200, 1.2f, 16)
    private val lowOrb = ORB.create(420)
    private val candidateDiagnostics = linkedMapOf<String, Int>()
    private fun count(reason: String) { candidateDiagnostics[reason] = (candidateDiagnostics[reason] ?: 0) + 1 }
    private val matcher = DescriptorMatcher.create(DescriptorMatcher.BRUTEFORCE_HAMMING)
    private var previousImage = Mat(360, 640, CvType.CV_8UC1)
    private var currentImage = Mat(360, 640, CvType.CV_8UC1)
    private val gray = ByteArray(640 * 360)
    private val geometry = VideoVisualGeometry(intrinsics, sensorOrientation)
    private var attemptedPairs = 0
    private var matches = 0
    private var inliers = 0

    fun add(pts: Long, pose: Quaternion, luma: ByteArray, revisitLuma: () -> ByteArray) {
        luma.copyInto(gray)
        currentImage.put(0, 0, gray)
        val forward = pose.rotate(Vec(0.0, 0.0, -1.0))
        val heading = (Math.toDegrees(atan2(forward.x, forward.y)) + 360) % 360
        val pitch = Math.toDegrees(asin(forward.z.coerceIn(-1.0, 1.0)))
        val ring = ringPitches.indices.minByOrNull { abs(ringPitches[it] - pitch) } ?: 0
        val index = nodes.size
        val last = nodes.lastOrNull()
        nodes += Node(pts, pose, forward, heading, ring)
        if (last != null && pts - last.pts <= 280_000) {
            if (!addEdge(index - 1, index, "temporal_lk", tracks(previousImage, currentImage))) {
                val lowFrom = Mat()
                val lowTo = Mat()
                try {
                    Imgproc.resize(previousImage, lowFrom, Size(320.0, 180.0), 0.0, 0.0, Imgproc.INTER_NEAREST)
                    Imgproc.resize(currentImage, lowTo, Size(320.0, 180.0), 0.0, 0.0, Imgproc.INTER_NEAREST)
                    count("temporal_lk_low_resolution_retry")
                    addEdge(index - 1, index, "temporal_lk", tracks(lowFrom, lowTo), 320)
                } finally { lowFrom.release(); lowTo.release() }
            }
        }
        val landmark = landmarks.lastOrNull()?.let { nodes[it.node] }
        if (landmark == null || (pts - landmark.pts >= 900_000 &&
                (forward.dot(landmark.forward) < cos(Math.toRadians(10.0)) || ring != landmark.ring))) {
            val high = Mat(720, 1280, CvType.CV_8UC1)
            try {
                high.put(0, 0, revisitLuma())
                visit(index, high)
            } finally { high.release() }
        }
        val ready = currentImage
        currentImage = previousImage
        previousImage = ready
    }

    private fun tracks(from: Mat, to: Mat): List<Pair<Point, Point>> {
        val corners = MatOfPoint()
        val initial = MatOfPoint2f()
        val next = MatOfPoint2f()
        val backwards = MatOfPoint2f()
        val forwardStatus = MatOfByte()
        val backwardStatus = MatOfByte()
        val errors = MatOfFloat()
        try {
            val scale = from.cols() / 320.0
            Imgproc.goodFeaturesToTrack(from, corners, if (scale > 1) 240 else 140, .015, 7.0 * scale)
            val source = corners.toArray()
            if (source.isEmpty()) return emptyList()
            initial.fromArray(*source)
            Video.calcOpticalFlowPyrLK(from, to, initial, next, forwardStatus, errors, Size(21.0 * scale, 21.0 * scale), if (scale > 1) 4 else 3)
            Video.calcOpticalFlowPyrLK(to, from, next, backwards, backwardStatus, errors, Size(21.0 * scale, 21.0 * scale), if (scale > 1) 4 else 3)
            val target = next.toArray()
            val reverse = backwards.toArray()
            val validForward = forwardStatus.toArray()
            val validBackward = backwardStatus.toArray()
            return source.indices.mapNotNull { i ->
                if (validForward[i] == 0.toByte() || validBackward[i] == 0.toByte() ||
                    hypot(source[i].x - reverse[i].x, source[i].y - reverse[i].y) > 1.5 * scale ||
                    target[i].x !in scale..(318.0 * scale) || target[i].y !in scale..(178.0 * scale)) null
                else Point(source[i].x / scale, source[i].y / scale) to Point(target[i].x / scale, target[i].y / scale)
            }
        } finally {
            listOf(corners, initial, next, backwards, forwardStatus, backwardStatus, errors).forEach { it.release() }
        }
    }

    private fun visit(index: Int, image: Mat) {
        val descriptors = Mat()
        val lowDescriptors = Mat()
        val lowImage = Mat()
        val lowKeypoints = MatOfKeyPoint()
        val keypoints = MatOfKeyPoint()
        val mask = Mat()
        try {
            orb.detectAndCompute(image, mask, keypoints, descriptors)
            Imgproc.resize(image, lowImage, Size(320.0, 180.0), 0.0, 0.0, Imgproc.INTER_NEAREST)
            lowOrb.detectAndCompute(lowImage, mask, lowKeypoints, lowDescriptors)
            if (descriptors.empty() && lowDescriptors.empty()) return
            val current = Features(index, keypoints.toArray().map { Point(it.pt.x / 4, it.pt.y / 4) }.toTypedArray(), descriptors,
                lowKeypoints.toArray().map { it.pt }.toTypedArray(), lowDescriptors)
            val node = nodes[index]
            // Classify before applying independent budgets. Ring indices are capture order,
            // not elevation order (0, positive rings, negative rings).
            val rankedRings = ringPitches.indices.sortedBy { ringPitches[it] }
            val connected = componentNodes().first { index in it }.toHashSet()
            val classified = landmarks.mapNotNull { old ->
                count("considered")
                val previous = nodes[old.node]
                val overlap = geometry.overlap(previous.pose, node.pose)
                if (overlap < .08) { count("insufficient_fov_overlap"); return@mapNotNull null }
                val kind = if (previous.ring != node.ring) "cross_ring_orb"
                    else if (isLoop(old.node, index, node.ring)) "loop_orb" else "temporal_orb"
                if (node.pts - previous.pts < 2_500_000) {
                    count("${kind}_too_recent"); return@mapNotNull null
                }
                if (kind == "temporal_orb" && old.node in connected) {
                    count("temporal_already_connected_lk"); return@mapNotNull null
                }
                val adjacent = abs(rankedRings.indexOf(previous.ring) - rankedRings.indexOf(node.ring)) == 1
                Triple(old, kind, overlap + (if (adjacent) 1.0 else 0.0) + (if (old.node !in connected) 2.0 else 0.0))
            }
            val candidates = classified.groupBy { it.second }.flatMap { (kind, group) ->
                val limit = when (kind) { "cross_ring_orb" -> 10; "loop_orb" -> 5; else -> 3 }
                val ranked = group.sortedByDescending { it.third }
                repeat((ranked.size - limit).coerceAtLeast(0)) { count("${kind}_budget") }
                ranked.take(limit)
            }
            for ((candidate, kind) in candidates) {
                count("${kind}_matching")
                if (!addEdge(candidate.node, index, kind, match(candidate, current, false), 1280)) {
                    count("${kind}_low_resolution_retry")
                    addEdge(candidate.node, index, kind, match(candidate, current, true), 320)
                }
            }
            // Preserve the first landmark in each ring/azimuth sector for late loop closure.
            if (landmarks.size >= 360) {
                val seen = HashSet<Pair<Int, Int>>()
                val redundant = landmarks.indexOfFirst {
                    val n = nodes[it.node]
                    !seen.add(n.ring to (n.heading / 15).toInt())
                }
                if (redundant >= 0) { landmarks.removeAt(redundant).release(); count("retention_redundant_sector") }
                else { count("retention_capacity"); return }
            }
            landmarks += current
        } finally {
            mask.release()
            keypoints.release()
            lowImage.release()
            lowKeypoints.release()
            if (landmarks.lastOrNull()?.descriptors !== descriptors) { descriptors.release(); lowDescriptors.release() }
        }
    }

    private fun match(from: Features, to: Features, low: Boolean): List<Pair<Point, Point>> {
        val a = if (low) from.lowDescriptors else from.descriptors
        val b = if (low) to.lowDescriptors else to.descriptors
        if (a.empty() || b.empty()) return emptyList()
        val ap = if (low) from.lowPoints else from.points
        val bp = if (low) to.lowPoints else to.points
        val matched = ArrayList<MatOfDMatch>()
        try {
            matcher.knnMatch(a, b, matched, 2)
            return matched.mapNotNull { set ->
                val pair = set.toArray()
                pair.firstOrNull()?.takeIf { pair.size == 2 && it.distance < .76f * pair[1].distance }
            }.sortedBy { it.distance }.distinctBy { it.trainIdx }.map { ap[it.queryIdx] to bp[it.trainIdx] }
        } finally { matched.forEach { it.release() } }
    }

    private fun isLoop(from: Int, to: Int, ring: Int): Boolean =
        (from..to).asSequence().map { nodes[it] }.filter { it.ring == ring }
            .map { (it.heading / 15).toInt() }.distinct().count() >= 21

    private fun bearing(point: Point): Vec = geometry.bearing(point.x, point.y)

    private fun addEdge(from: Int, to: Int, kind: String, pairs: List<Pair<Point, Point>>, sourceWidth: Int = 640): Boolean {
        attemptedPairs++
        matches += pairs.size
        if (pairs.size < 16) { count("${kind}_too_few_matches"); return false }
        val rays = pairs.map { bearing(it.first) to bearing(it.second) }
        val estimate = refiner.estimateRotation(rays.map { it.first }, rays.map { it.second }, from * 1009 + to) ?: run { count("${kind}_rotation_estimation_failed"); return false }
        val initial = nodes[to].pose.conjugate().multiply(nodes[from].pose)
        if (estimate.inliers.size < pairs.size * .45) { count("${kind}_low_inlier_ratio"); return false }
        if (distance(initial, estimate.rotation) > 8) { count("${kind}_inertial_divergence"); return false }
        val occupied = estimate.inliers.map { pairs[it].first }.map { (it.x / 80).toInt() to (it.y / 60).toInt() }.distinct().size
        val targetOccupied = estimate.inliers.map { pairs[it].second }
            .map { (it.x / 80).toInt() to (it.y / 60).toInt() }.distinct().size
        if (kind != "temporal_lk" && minOf(occupied, targetOccupied) < 4) { count("${kind}_poor_spatial_distribution"); return false }
        count("${kind}_accepted")
        inliers += estimate.inliers.size
        val weight = estimate.inliers.size.coerceAtMost(48)
        val stride = ((estimate.inliers.size + 23) / 24).coerceAtLeast(1)
        val residualSamples = estimate.inliers.filterIndexed { index, _ -> index % stride == 0 }.map(rays::get)
        edges += Edge(RelativeConstraint(from, to, estimate.rotation, weight), kind, residualSamples,
            pairs.size, estimate.inliers.size, occupied, distance(initial, estimate.rotation), sourceWidth)
        count("${kind}_accepted_${sourceWidth}px")
        return true
    }

    fun report(): Map<String, Any?> {
        val initial = nodes.map { it.pose }
        val groups = componentNodes()
        val refined = initial.toMutableList()
        // Each component has its own sensor anchor. No visual alignment is implied
        // between disconnected components.
        for (group in groups) {
            val local = group.withIndex().associate { it.value to it.index }
            val componentEdges = edges.filter { it.constraint.from in local }
            if (componentEdges.isNotEmpty()) {
                // Huber IRLS: reduce influence of inconsistent constraints, keeping
                // sensor regularization and the original 8 degree acceptance gate.
                repeat(3) {
                    val constraints = componentEdges.map { edge ->
                        val c = edge.constraint
                        val error = edgeResidual(edge, refined)
                        val robustWeight = minOf(1.0, 1.0 / error.coerceAtLeast(1e-6))
                        RelativeConstraint(local.getValue(c.from), local.getValue(c.to), c.rotation,
                            (c.weight * robustWeight).toInt().coerceAtLeast(1))
                    }
                    val solution = VideoRotationRefinement.optimize(group.map(initial::get), constraints)
                    group.forEachIndexed { i, global -> refined[global] = solution[i] }
                }
            }
        }
        val before = residual(initial)
        val after = residual(refined)
        val corrections = initial.indices.map { distance(initial[it], refined[it]) }
        val componentReports = groups.mapIndexed { id, group ->
            val member = group.toHashSet()
            val associated = edges.filter { it.constraint.from in member }
            val pre = associated.takeIf { it.isNotEmpty() }?.map { edgeResidual(it, initial) }?.average()
            val post = associated.takeIf { it.isNotEmpty() }?.map { edgeResidual(it, refined) }?.average()
            mapOf("id" to id, "nodes" to group.size, "anchorNode" to group.first(),
                "edgeTypes" to associated.groupingBy { it.kind }.eachCount(),
                "residualBeforeDegrees" to pre, "residualAfterDegrees" to post,
                "maxCorrectionDegrees" to group.maxOf { corrections[it] },
                "residualAccepted" to if (pre == null || post == null) null else post <= pre)
        }
        val reasons = VideoRefinementValidation.rejectionReasons(
            edges.size, edges.count { it.kind == "loop_orb" }, groups.size, before, after,
            componentReports.none { it["residualAccepted"] == false }, corrections,
        )
        val accepted = reasons.isEmpty() && before != null && after != null
        val output = if (accepted) refined else initial
        val sorted = corrections.sorted()
        fun percentile(p: Double): Double? {
            if (sorted.isEmpty()) return null
            val position = p * (sorted.size - 1)
            val lower = position.toInt()
            return sorted[lower] + (sorted[kotlin.math.ceil(position).toInt()] - sorted[lower]) * (position - lower)
        }
        val loop = edges.filter { it.kind == "loop_orb" }
        return mapOf(
            "status" to if (accepted) "refined" else reasons.firstOrNull(),
            "rejectionReasons" to reasons,
            "globallyValidated" to accepted,
            "visualCorrespondencesFound" to edges.isNotEmpty(),
            "loopClosureDetected" to edges.any { it.kind == "loop_orb" },
            "graphConnected" to (groups.size == 1),
            "acceptanceCorrectionLimitDegrees" to 8.0,
            "componentReports" to componentReports,
            "robustOptimization" to "per_component_sensor_prior_each_update_huber_1deg_3_passes",
            "downweightedEdges" to edges.count { edgeResidual(it, refined) > 1.0 },
            "candidateDiagnostics" to candidateDiagnostics,
            "edgeDiagnostics" to edges.map { edge ->
                val c = edge.constraint
                mapOf("from" to c.from, "to" to c.to, "kind" to edge.kind,
                    "fromRing" to nodes[c.from].ring, "toRing" to nodes[c.to].ring,
                    "matches" to edge.matchCount, "inliers" to edge.inlierCount,
                    "occupiedCells" to edge.occupiedCells, "inertialDivergenceDegrees" to edge.inertialDivergence, "sourceWidth" to edge.sourceWidth,
                    "residualBeforeDegrees" to edgeResidual(edge, initial),
                    "residualAfterDegrees" to edgeResidual(edge, refined))
            },
            "correctionMaxDegrees" to corrections.maxOrNull(),
            "correctionMeanDegrees" to corrections.takeIf { it.isNotEmpty() }?.average(),
            "correctionMedianDegrees" to percentile(.5),
            "correctionP90Degrees" to percentile(.9),
            "correctionP95Degrees" to percentile(.95),
            "correctionP99Degrees" to percentile(.99),
            "nodesAtOrAbove8Degrees" to corrections.count { it >= 8.0 },
            "excessiveCorrectionNodes" to nodes.indices.filter { corrections[it] >= 8.0 }.map { i ->
                val associated = edges.filter { it.constraint.from == i || it.constraint.to == i }
                mapOf("nodeId" to i, "ptsUs" to nodes[i].pts, "ring" to nodes[i].ring,
                    "component" to groups.indexOfFirst { i in it }, "correctionDegrees" to corrections[i],
                    "residualBeforeDegrees" to associated.takeIf { it.isNotEmpty() }?.map { edgeResidual(it, initial) }?.average(),
                    "residualAfterDegrees" to associated.takeIf { it.isNotEmpty() }?.map { edgeResidual(it, refined) }?.average(),
                    "edgeCount" to associated.size, "edgeTypes" to associated.groupingBy { it.kind }.eachCount())
            },
            "nodes" to nodes.size,
            "candidatePolicy" to mapOf("minimumSolidAngleOverlap" to .08,
                "loopBudget" to 5, "crossRingBudget" to 10, "temporalBridgeBudget" to 3,
                "landmarkCapacity" to 360, "orbFeatures" to 1200, "orbPyramidLevels" to 16, "lowResolutionRetry" to true),
            "processingResolutions" to mapOf("metrics" to listOf(320, 180), "flow" to listOf(640, 360), "orb" to listOf(1280, 720)),
            "pairsEvaluated" to attemptedPairs,
            "pairsAccepted" to edges.size,
            "pairsRejected" to attemptedPairs - edges.size,
            "visualCorrespondencesAccepted" to inliers,
            "visualCorrespondencesRejected" to matches - inliers,
            "temporalEdges" to edges.count { it.kind == "temporal_lk" },
            "crossRingEdges" to edges.count { it.kind == "cross_ring_orb" },
            "loopEdges" to loop.size,
            "components" to groups.map { it.size }.sortedDescending(),
            "angularResidualBeforeDegrees" to before,
            "angularResidualAfterDegrees" to after,
            "approximateReprojectionResidualBeforePx" to before?.let { Math.toRadians(it) * intrinsics.fx },
            "approximateReprojectionResidualAfterPx" to after?.let { Math.toRadians(it) * intrinsics.fx },
            "loopResidualBeforeDegrees" to loop.takeIf { it.isNotEmpty() }?.map { edgeResidual(it, initial) }?.average(),
            "loopResidualAfterDegrees" to loop.takeIf { it.isNotEmpty() }?.map { edgeResidual(it, refined) }?.average(),
            "poses" to nodes.indices.map { i ->
                val q = output[i]
                mapOf("ptsUs" to nodes[i].pts, "quaternion" to listOf(q.w, q.x, q.y, q.z))
            },
        )
    }

    private fun residual(poses: List<Quaternion>): Double? =
        edges.takeIf { it.isNotEmpty() }?.map { edgeResidual(it, poses) }?.average()

    private fun edgeResidual(edge: Edge, poses: List<Quaternion>): Double {
        val c = edge.constraint
        val rotation = poses[c.to].conjugate().multiply(poses[c.from])
        return edge.bearings.map { (a, b) ->
            Math.toDegrees(acos(rotation.rotate(a).dot(b).coerceIn(-1.0, 1.0)))
        }.average()
    }

    private fun distance(a: Quaternion, b: Quaternion): Double {
        val dot = abs(a.w * b.w + a.x * b.x + a.y * b.y + a.z * b.z)
        return Math.toDegrees(2 * acos(dot.coerceIn(0.0, 1.0)))
    }

    private fun componentNodes(): List<List<Int>> {
        val parents = IntArray(nodes.size) { it }
        fun root(index: Int): Int {
            var i = index
            while (parents[i] != i) i = parents[i]
            return i
        }
        for (edge in edges) parents[root(edge.constraint.to)] = root(edge.constraint.from)
        return nodes.indices.groupBy { root(it) }.values.toList()
    }

    override fun close() {
        previousImage.release()
        currentImage.release()
        landmarks.forEach { it.release() }
        orb.clear()
        lowOrb.clear()
        matcher.clear()
    }
}
