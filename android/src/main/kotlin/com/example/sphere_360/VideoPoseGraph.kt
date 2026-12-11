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
import org.opencv.features2d.SIFT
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
    private val auditPairs: Set<Pair<Int, Int>> = emptySet(),
) : AutoCloseable {
    private data class Node(val pts: Long, val pose: Quaternion, val forward: Vec, val heading: Double, val ring: Int, var sensorConfidence: Double = 1.0)
    private data class Features(val node: Int, val points: Array<Point>, val descriptors: Mat,
                                val lowPoints: Array<Point>, val lowDescriptors: Mat) {
        fun release() { descriptors.release(); lowDescriptors.release() }
    }
    private data class Edge(val constraint: RelativeConstraint, val kind: String, val bearings: List<Pair<Vec, Vec>>,
                            val matchCount: Int, val inlierCount: Int, val occupiedCells: Int, val inertialDivergence: Double, val sourceWidth: Int, val matchingVariant: String)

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
    private val pairAttempts = ArrayList<Map<String, Any?>>()
    private val sensorIntervals = linkedMapOf<Int, Map<String, Any?>>()
    private val missingTemporal = ArrayList<Pair<Int, Int>>()
    private var recoveryPrevious: Features? = null
    private var recoveryPreviousImage: Mat? = null
    private var recoveryFrames = 0
    private var recoveryMatchCpuMs = 0L
    private var recoveryMatchWallNanos = 0L
    private var recoveryNativeHeapPeak = 0L
    private var recoveryDescriptorPeak = 0L
    private var lastTrackStats: Map<String, Any?> = emptyMap()

    fun add(pts: Long, pose: Quaternion, luma: ByteArray, intervalEvidence: Map<String, Any?> = emptyMap(), revisitLuma: () -> ByteArray) {
        luma.copyInto(gray)
        currentImage.put(0, 0, gray)
        val forward = pose.rotate(Vec(0.0, 0.0, -1.0))
        val heading = (Math.toDegrees(atan2(forward.x, forward.y)) + 360) % 360
        val pitch = Math.toDegrees(asin(forward.z.coerceIn(-1.0, 1.0)))
        val ring = ringPitches.indices.minByOrNull { abs(ringPitches[it] - pitch) } ?: 0
        val index = nodes.size
        val last = nodes.lastOrNull()
        nodes += Node(pts, pose, forward, heading, ring)
        sensorIntervals[index] = intervalEvidence
        if (intervalEvidence["orientationDiscontinuitySuspected"] == true) {
            nodes[index].sensorConfidence = .25
            if (index > 0) nodes[index - 1].sensorConfidence = .25
        }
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
            if (edges.none { it.constraint.from == index - 1 && it.constraint.to == index && it.kind == "temporal_lk" })
                missingTemporal += (index - 1 to index)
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

    fun temporalRecoveryPts(): Set<Long> = missingTemporal.flatMap { listOf(nodes[it.first].pts, nodes[it.second].pts) }.toSet()

    /** Second sequential decode samples only failed endpoints; retains at most two descriptor sets. */
    fun recoverTemporal(pts: Long, luma: ByteArray) {
        val index = nodes.indexOfFirst { it.pts == pts }
        if (index < 0) return
        val started = System.nanoTime()
        val cpuStarted = android.os.Process.getElapsedCpuTime()
        val image = Mat(720, 1280, CvType.CV_8UC1)
        val descriptors = Mat()
        val keypoints = MatOfKeyPoint()
        val mask = Mat()
        try {
            image.put(0, 0, luma)
            orb.detectAndCompute(image, mask, keypoints, descriptors)
            val current = Features(index, keypoints.toArray().map { Point(it.pt.x/4, it.pt.y/4) }.toTypedArray(),
                descriptors, emptyArray(), Mat())
            recoveryFrames++
            recoveryNativeHeapPeak = maxOf(recoveryNativeHeapPeak, android.os.Debug.getNativeHeapAllocatedSize())
            val previous = recoveryPrevious
            recoveryDescriptorPeak = maxOf(recoveryDescriptorPeak, descriptors.total()*descriptors.elemSize().toLong() +
                (previous?.descriptors?.let { it.total()*it.elemSize().toLong() } ?: 0L))
            if (previous != null && (previous.node to index) in missingTemporal) {
                if (!addEdge(previous.node, index, "temporal_orb_recovery", match(previous, current, false), 1280)) {
                    recoveryPreviousImage?.let { recoverWithSift(previous.node, index, it, image) }
                }
            }
            recoveryPreviousImage?.release()
            recoveryPreviousImage = if (missingTemporal.any { it.first == index }) image.clone() else null
            recoveryPrevious = current
            previous?.release()
        } finally {
            image.release(); keypoints.release(); mask.release()
            if (recoveryPrevious?.descriptors !== descriptors) descriptors.release()
            recoveryMatchCpuMs += android.os.Process.getElapsedCpuTime() - cpuStarted
            recoveryMatchWallNanos += System.nanoTime() - started
        }
    }

    private fun recoverWithSift(from: Int, to: Int, a: Mat, b: Mat) {
        // SIFT is present in the pinned OpenCV 4.10.0 AAR. Only failed temporal
        // pairs use it; no full-resolution video trajectory or landmark store.
        val sift = SIFT.create(1200)
        val da=Mat(); val db=Mat(); val ka=MatOfKeyPoint(); val kb=MatOfKeyPoint(); val mask=Mat()
        val sets=ArrayList<MatOfDMatch>()
        val l2=DescriptorMatcher.create(DescriptorMatcher.BRUTEFORCE)
        try {
            sift.detectAndCompute(a,mask,ka,da); sift.detectAndCompute(b,mask,kb,db)
            recoveryNativeHeapPeak=maxOf(recoveryNativeHeapPeak,android.os.Debug.getNativeHeapAllocatedSize())
            recoveryDescriptorPeak=maxOf(recoveryDescriptorPeak,(da.total()*da.elemSize()+db.total()*db.elemSize()).toLong())
            val ap=ka.toArray(); val bp=kb.toArray()
            val pairs = if (da.empty() || db.rows()<2) emptyList() else {
                l2.knnMatch(da,db,sets,2)
                sets.mapNotNull { set ->
                    val p=set.toArray()
                    p.firstOrNull()?.takeIf { p.size==2 && it.distance < .76f*p[1].distance }
                }.sortedBy { it.distance }.distinctBy { it.trainIdx }.map {
                    Point(ap[it.queryIdx].pt.x/4,ap[it.queryIdx].pt.y/4) to Point(bp[it.trainIdx].pt.x/4,bp[it.trainIdx].pt.y/4)
                }
            }
            addEdge(from,to,"temporal_sift_recovery",pairs,1280,"sift_ratio")
        } finally {
            sets.forEach { it.release() }; da.release(); db.release(); ka.release(); kb.release(); mask.release()
            sift.clear(); l2.clear()
        }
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
            if (source.isEmpty()) {
                lastTrackStats = mapOf("detectedCorners" to 0, "validTracks" to 0)
                return emptyList()
            }
            initial.fromArray(*source)
            Video.calcOpticalFlowPyrLK(from, to, initial, next, forwardStatus, errors, Size(21.0 * scale, 21.0 * scale), if (scale > 1) 4 else 3)
            Video.calcOpticalFlowPyrLK(to, from, next, backwards, backwardStatus, errors, Size(21.0 * scale, 21.0 * scale), if (scale > 1) 4 else 3)
            val target = next.toArray()
            val reverse = backwards.toArray()
            val validForward = forwardStatus.toArray()
            val validBackward = backwardStatus.toArray()
            var statusRejected = 0
            var forwardBackwardRejected = 0
            var boundsRejected = 0
            val pairs = source.indices.mapNotNull { i ->
                when {
                    validForward[i] == 0.toByte() || validBackward[i] == 0.toByte() -> { statusRejected++; null }
                    hypot(source[i].x - reverse[i].x, source[i].y - reverse[i].y) > 1.5 * scale -> { forwardBackwardRejected++; null }
                    target[i].x !in scale..(318.0 * scale) || target[i].y !in scale..(178.0 * scale) -> { boundsRejected++; null }
                    else -> Point(source[i].x / scale, source[i].y / scale) to Point(target[i].x / scale, target[i].y / scale)
                }
            }
            lastTrackStats = mapOf("detectedCorners" to source.size, "statusRejected" to statusRejected,
                "forwardBackwardRejected" to forwardBackwardRejected, "boundsRejected" to boundsRejected,
                "validTracks" to pairs.size)
            return pairs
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
                val sorted = group.sortedByDescending { it.third }
                val ranked = if (kind == "cross_ring_orb") {
                    val queues = sorted.groupBy { nodes[it.first.node].ring }.values.map { it.toMutableList() }
                    buildList {
                        while (queues.any { it.isNotEmpty() }) queues.forEach { if (it.isNotEmpty()) add(it.removeAt(0)) }
                    }
                } else sorted
                repeat((ranked.size - limit).coerceAtLeast(0)) { count("${kind}_budget") }
                ranked.take(limit)
            }
            for ((candidate, kind) in candidates) {
                count("${kind}_matching")
                if (!addEdge(candidate.node, index, kind, match(candidate, current, false), 1280)) {
                    count("${kind}_low_resolution_retry")
                    if (!addEdge(candidate.node, index, kind, match(candidate, current, true), 320) && kind == "cross_ring_orb") {
                        count("cross_ring_projected_overlap_attempts")
                        addEdge(candidate.node, index, kind, matchProjected(candidate, current), 1280, "projected_overlap_mutual")
                    }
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

    /** Restrict both descriptor searches to their calibrated overlap. Reciprocal
     * ratio matches and the unchanged RANSAC/spatial/inertial gates still apply. */
    private fun matchProjected(from: Features, to: Features): List<Pair<Point, Point>> {
        val rotation = nodes[to.node].pose.conjugate().multiply(nodes[from.node].pose)
        val aIds = from.points.indices.filter { geometry.project(rotation.rotate(bearing(from.points[it]))) != null }
        val bIds = to.points.indices.filter { geometry.project(rotation.conjugate().rotate(bearing(to.points[it]))) != null }
        if (aIds.size < 2 || bIds.size < 2) return emptyList()
        fun subset(features: Features, ids: List<Int>): Mat {
            val output = Mat(ids.size, features.descriptors.cols(), features.descriptors.type())
            ids.forEachIndexed { i, original ->
                val source = features.descriptors.row(original); val target = output.row(i)
                try { source.copyTo(target) } finally { source.release(); target.release() }
            }
            return output
        }
        val a = subset(from, aIds); val b = subset(to, bIds)
        val forward = ArrayList<MatOfDMatch>(); val reverse = ArrayList<MatOfDMatch>()
        try {
            matcher.knnMatch(a, b, forward, 2); matcher.knnMatch(b, a, reverse, 2)
            val backwards = reverse.mapNotNull { set ->
                val p=set.toArray()
                p.firstOrNull()?.takeIf { p.size==2 && it.distance < .76f*p[1].distance }
            }.associate { it.queryIdx to it.trainIdx }
            return forward.mapNotNull { set ->
                val p=set.toArray()
                val m=p.firstOrNull()?.takeIf { p.size==2 && it.distance < .76f*p[1].distance }
                if (m == null || backwards[m.trainIdx] != m.queryIdx) return@mapNotNull null
                val x=from.points[aIds[m.queryIdx]]; val y=to.points[bIds[m.trainIdx]]
                // Sensor projection is only a search gate, never a visual edge.
                if (rotation.rotate(bearing(x)).dot(bearing(y)) < cos(Math.toRadians(8.0))) null else x to y
            }
        } finally {
            a.release(); b.release(); (forward+reverse).forEach { it.release() }
        }
    }

    private fun isLoop(from: Int, to: Int, ring: Int): Boolean =
        (from..to).asSequence().map { nodes[it] }.filter { it.ring == ring }
            .map { (it.heading / 15).toInt() }.distinct().count() >= 21

    private fun bearing(point: Point): Vec = geometry.bearing(point.x, point.y)

    private fun addEdge(from: Int, to: Int, kind: String, pairs: List<Pair<Point, Point>>, sourceWidth: Int = 640, matchingVariant: String = "full_frame"): Boolean {
        attemptedPairs++
        matches += pairs.size
        val audit = linkedMapOf<String, Any?>("from" to from, "to" to to, "fromPtsUs" to nodes[from].pts,
            "toPtsUs" to nodes[to].pts, "kind" to kind, "sourceWidth" to sourceWidth, "matchingVariant" to matchingVariant, "matches" to pairs.size,
            "orientationDeltaDegrees" to distance(nodes[from].pose, nodes[to].pose))
        if (to == from + 1) audit["sensorInterval"] = sensorIntervals[to]
        if (kind == "temporal_lk") audit["lk"] = lastTrackStats
        fun finish(reason: String): Boolean {
            audit["result"] = reason
            if ((kind == "temporal_lk" && (reason != "accepted" || (from to to) in auditPairs)) || kind.endsWith("_recovery") || kind == "cross_ring_orb") pairAttempts += audit
            count("${kind}_$reason")
            if (matchingVariant != "full_frame") count("${matchingVariant}_$reason")
            return reason == "accepted"
        }
        if (pairs.size < 16) return finish("too_few_matches")
        val rays = pairs.map { bearing(it.first) to bearing(it.second) }
        if ((from to to) in auditPairs) {
            val old = SpherePoseRefiner(SpherePoseRefiner.Config(ransacIterations = 72))
                .estimateRotation(rays.map { it.first }, rays.map { it.second }, from*1009+to)
            audit["legacyEstimatorAudit"] = if (old == null) mapOf("result" to "rotation_estimation_failed") else {
                val rotation = nodes[to].pose.conjugate().multiply(nodes[from].pose)
                val residuals = old.inliers.map { i -> Math.toDegrees(acos(old.rotation.rotate(rays[i].first).dot(rays[i].second).coerceIn(-1.0,1.0))) }
                mapOf("reportedInliers" to old.inliers.size,
                    "refitInliersStillWithin2Degrees" to residuals.count { it <= 2.0 },
                    "refitResidualMeanDegrees" to residuals.average(),
                    "refitResidualMaxDegrees" to residuals.maxOrNull(),
                    "inertialDivergenceDegrees" to distance(rotation,old.rotation))
            }
        }
        val estimate = VideoRotationEstimator.estimate(rays.map { it.first }, rays.map { it.second }, from * 1009 + to)
            ?: return finish("rotation_estimation_failed")
        val initial = nodes[to].pose.conjugate().multiply(nodes[from].pose)
        audit["visualRotationDegrees"] = distance(Quaternion(1.0, 0.0, 0.0, 0.0), estimate.rotation)
        audit["inliers"] = estimate.inliers.size
        val verifiedResiduals = estimate.inliers.map { i -> Math.toDegrees(acos(estimate.rotation.rotate(rays[i].first).dot(rays[i].second).coerceIn(-1.0,1.0))) }
        audit["refitInlierResidualMeanDegrees"] = verifiedResiduals.average()
        audit["refitInlierResidualMaxDegrees"] = verifiedResiduals.maxOrNull()
        audit["inertialDivergenceDegrees"] = distance(initial, estimate.rotation)
        if (estimate.inliers.size < pairs.size * .45) return finish("low_inlier_ratio")
        if (distance(initial, estimate.rotation) > 8) return finish("inertial_divergence")
        val occupied = estimate.inliers.map { pairs[it].first }.map { (it.x / 80).toInt() to (it.y / 60).toInt() }.distinct().size
        val targetOccupied = estimate.inliers.map { pairs[it].second }
            .map { (it.x / 80).toInt() to (it.y / 60).toInt() }.distinct().size
        audit["occupiedCells"] = occupied
        audit["targetOccupiedCells"] = targetOccupied
        if (kind != "temporal_lk" && minOf(occupied, targetOccupied) < 4) return finish("poor_spatial_distribution")
        inliers += estimate.inliers.size
        val weight = estimate.inliers.size.coerceAtMost(48)
        val stride = ((estimate.inliers.size + 23) / 24).coerceAtLeast(1)
        val residualSamples = estimate.inliers.filterIndexed { index, _ -> index % stride == 0 }.map(rays::get)
        edges += Edge(RelativeConstraint(from, to, estimate.rotation, weight), kind, residualSamples,
            pairs.size, estimate.inliers.size, occupied, distance(initial, estimate.rotation), sourceWidth, matchingVariant)
        count("${kind}_accepted_${sourceWidth}px")
        return finish("accepted")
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
                    val solution = VideoRotationRefinement.optimize(group.map(initial::get), constraints, group.map { nodes[it].sensorConfidence })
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
            "rotationEstimator" to "davenport_jacobi_ransac72_threshold2deg_min12_refit_consensus_rechecked",
            "robustOptimization" to "per_component_sensor_prior_each_update_huber_1deg_3_passes",
            "downweightedEdges" to edges.count { edgeResidual(it, refined) > 1.0 },
            "candidateDiagnostics" to candidateDiagnostics,
            "pairAttemptDiagnostics" to pairAttempts,
            "temporalRecoveryProfile" to mapOf("sampledHighResolutionFrames" to recoveryFrames,
                "matchProcessCpuMs" to recoveryMatchCpuMs, "matchWallMs" to recoveryMatchWallNanos/1_000_000,
                "sampledNativeHeapPeakBytes" to recoveryNativeHeapPeak, "peakDescriptorBytes" to recoveryDescriptorPeak,
                "maximumRetainedFeatureSets" to 2, "maximumRetainedHighResolutionImagesBetweenCalls" to 1,
                "retainedImageBytesUpperBound" to 1280*720),
            "temporalGapsBeforeRecovery" to missingTemporal.map { (a,b) -> mapOf("from" to a, "to" to b) },
            "temporalGapsAfterRecovery" to missingTemporal.filter { (a,b) -> edges.none { it.constraint.from == a && it.constraint.to == b && it.kind.endsWith("_recovery") } }
                .map { (a,b) -> mapOf("from" to a, "to" to b) },
            "sensorDiscontinuities" to sensorIntervals.filterValues { it["orientationDiscontinuitySuspected"] == true }
                .map { (i,evidence) -> mapOf("from" to i-1, "to" to i, "evidence" to evidence,
                    "action" to "retain_original_pose_downweight_only_local_sensor_prior", "rawDataModified" to false) },
            "localSensorConfidence" to nodes.indices.filter { nodes[it].sensorConfidence < 1.0 }.map {
                mapOf("node" to it, "ptsUs" to nodes[it].pts, "priorConfidence" to nodes[it].sensorConfidence) },
            "edgeDiagnostics" to edges.map { edge ->
                val c = edge.constraint
                mapOf("from" to c.from, "to" to c.to, "kind" to edge.kind,
                    "fromRing" to nodes[c.from].ring, "toRing" to nodes[c.to].ring,
                    "matches" to edge.matchCount, "inliers" to edge.inlierCount,
                    "occupiedCells" to edge.occupiedCells, "inertialDivergenceDegrees" to edge.inertialDivergence, "sourceWidth" to edge.sourceWidth, "matchingVariant" to edge.matchingVariant,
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
                "crossRingRingDiversity" to "round_robin_after_priority_sort", "projectedOverlapRetry" to true,
                "landmarkCapacity" to 360, "orbFeatures" to 1200, "orbPyramidLevels" to 16, "lowResolutionRetry" to true),
            "processingResolutions" to mapOf("metrics" to listOf(320, 180), "flow" to listOf(640, 360), "orb" to listOf(1280, 720)),
            "pairsEvaluated" to attemptedPairs,
            "pairsAccepted" to edges.size,
            "pairsRejected" to attemptedPairs - edges.size,
            "visualCorrespondencesAccepted" to inliers,
            "visualCorrespondencesRejected" to matches - inliers,
            "temporalEdges" to edges.count { it.kind == "temporal_lk" || it.kind.endsWith("_recovery") },
            "temporalLkEdges" to edges.count { it.kind == "temporal_lk" },
            "temporalRecoveredEdges" to edges.count { it.kind.endsWith("_recovery") },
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

    /** Immutable inputs for an offline replay of the exact optimization pass.
     * The accepted visual measurements are exported without changing the graph. */
    fun replayData(report: Map<String, Any?>): Map<String, Any?> = mapOf(
        "schemaVersion" to 1,
        "optimizer" to "video_rotation_refinement_28_sweeps_huber_3_passes",
        "nodes" to nodes.map { node -> mapOf(
            "ptsUs" to node.pts,
            "ring" to node.ring,
            "originalQuaternion" to listOf(node.pose.w, node.pose.x, node.pose.y, node.pose.z),
            "sensorConfidence" to node.sensorConfidence,
        ) },
        "components" to componentNodes(),
        "edges" to edges.map { edge ->
            val c = edge.constraint
            mapOf(
                "from" to c.from, "to" to c.to, "kind" to edge.kind,
                "weight" to c.weight,
                "rotation" to listOf(c.rotation.w, c.rotation.x, c.rotation.y, c.rotation.z),
                "bearings" to edge.bearings.map { (a, b) ->
                    listOf(listOf(a.x, a.y, a.z), listOf(b.x, b.y, b.z))
                },
            )
        },
        "expected" to mapOf(
            "correctionMaxDegrees" to report["correctionMaxDegrees"],
            "angularResidualBeforeDegrees" to report["angularResidualBeforeDegrees"],
            "angularResidualAfterDegrees" to report["angularResidualAfterDegrees"],
            "excessiveCorrectionNodes" to report["excessiveCorrectionNodes"],
        ),
    )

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
        recoveryPrevious?.release()
        recoveryPrevious = null
        recoveryPreviousImage?.release()
        recoveryPreviousImage = null
        orb.clear()
        lowOrb.clear()
        matcher.clear()
    }
}
