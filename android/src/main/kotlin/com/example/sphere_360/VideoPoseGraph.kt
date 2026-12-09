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
import kotlin.math.sin

/** Calibrated rotation constraints from consecutive luma frames and revisited regions. */
internal class VideoPoseGraph(
    private val intrinsics: SpherePoseRefiner.Intrinsics,
    sensorOrientation: Int,
    private val ringPitches: List<Double>,
) : AutoCloseable {
    private data class Node(val pts: Long, val pose: Quaternion, val forward: Vec, val heading: Double, val ring: Int)
    private data class Features(val node: Int, val points: Array<Point>, val descriptors: Mat)
    private data class Edge(val constraint: RelativeConstraint, val kind: String, val bearings: List<Pair<Vec, Vec>>)

    private val refiner = SpherePoseRefiner(SpherePoseRefiner.Config(iterations = 28, sensorRegularization = .07, ransacIterations = 72))
    private val nodes = ArrayList<Node>()
    private val edges = ArrayList<Edge>()
    private val landmarks = ArrayList<Features>()
    private val orb = ORB.create(420)
    private val matcher = DescriptorMatcher.create(DescriptorMatcher.BRUTEFORCE_HAMMING)
    private var previousImage = Mat(180, 320, CvType.CV_8UC1)
    private var currentImage = Mat(180, 320, CvType.CV_8UC1)
    private val gray = ByteArray(320 * 180)
    private val angle = Math.toRadians(-sensorOrientation.toDouble())
    private var attemptedPairs = 0
    private var matches = 0
    private var inliers = 0

    fun add(pts: Long, pose: Quaternion, luma: IntArray) {
        for (index in luma.indices) gray[index] = luma[index].toByte()
        currentImage.put(0, 0, gray)
        val forward = pose.rotate(Vec(0.0, 0.0, -1.0))
        val heading = (Math.toDegrees(atan2(forward.x, forward.y)) + 360) % 360
        val pitch = Math.toDegrees(asin(forward.z.coerceIn(-1.0, 1.0)))
        val ring = ringPitches.indices.minByOrNull { abs(ringPitches[it] - pitch) } ?: 0
        val index = nodes.size
        val last = nodes.lastOrNull()
        nodes += Node(pts, pose, forward, heading, ring)
        if (last != null && pts - last.pts <= 280_000) {
            addEdge(index - 1, index, "temporal_lk", tracks(previousImage, currentImage))
        }
        val landmark = landmarks.lastOrNull()?.let { nodes[it.node] }
        if (landmark == null || (pts - landmark.pts >= 900_000 &&
                (forward.dot(landmark.forward) < cos(Math.toRadians(10.0)) || ring != landmark.ring))) {
            visit(index, currentImage)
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
            Imgproc.goodFeaturesToTrack(from, corners, 140, .015, 7.0)
            val source = corners.toArray()
            if (source.isEmpty()) return emptyList()
            initial.fromArray(*source)
            Video.calcOpticalFlowPyrLK(from, to, initial, next, forwardStatus, errors)
            Video.calcOpticalFlowPyrLK(to, from, next, backwards, backwardStatus, errors)
            val target = next.toArray()
            val reverse = backwards.toArray()
            val validForward = forwardStatus.toArray()
            val validBackward = backwardStatus.toArray()
            return source.indices.mapNotNull { i ->
                if (validForward[i] == 0.toByte() || validBackward[i] == 0.toByte() ||
                    hypot(source[i].x - reverse[i].x, source[i].y - reverse[i].y) > 1.5 ||
                    target[i].x !in 1.0..318.0 || target[i].y !in 1.0..178.0) null
                else source[i] to target[i]
            }
        } finally {
            listOf(corners, initial, next, backwards, forwardStatus, backwardStatus, errors).forEach { it.release() }
        }
    }

    private fun visit(index: Int, image: Mat) {
        val descriptors = Mat()
        val keypoints = MatOfKeyPoint()
        val mask = Mat()
        try {
            orb.detectAndCompute(image, mask, keypoints, descriptors)
            if (descriptors.empty()) return
            val current = Features(index, keypoints.toArray().map { it.pt }.toTypedArray(), descriptors)
            val node = nodes[index]
            val candidates = landmarks.asSequence()
                .filter { old -> node.pts - nodes[old.node].pts >= 2_500_000 }
                .filter { old -> node.forward.dot(nodes[old.node].forward) >= cos(Math.toRadians(36.0)) }
                .sortedByDescending { old -> node.forward.dot(nodes[old.node].forward) }
                .take(5)
            for (candidate in candidates) {
                val previous = nodes[candidate.node]
                val kind = if (previous.ring != node.ring) "cross_ring_orb"
                    else if (isLoop(candidate.node, index, node.ring)) "loop_orb"
                    else continue
                val matched = ArrayList<MatOfDMatch>()
                try {
                    matcher.knnMatch(candidate.descriptors, descriptors, matched, 2)
                    val pairs = matched.mapNotNull { set ->
                        val pair = set.toArray()
                        if (pair.size == 2 && pair[0].distance < .76f * pair[1].distance) {
                            candidate.points[pair[0].queryIdx] to current.points[pair[0].trainIdx]
                        } else null
                    }
                    addEdge(candidate.node, index, kind, pairs)
                } finally {
                    matched.forEach { it.release() }
                }
            }
            if (landmarks.size == 180) landmarks.removeAt(0).descriptors.release()
            landmarks += current
        } finally {
            mask.release()
            keypoints.release()
            if (landmarks.lastOrNull()?.descriptors !== descriptors) descriptors.release()
        }
    }

    private fun isLoop(from: Int, to: Int, ring: Int): Boolean =
        (from..to).asSequence().map { nodes[it] }.filter { it.ring == ring }
            .map { (it.heading / 15).toInt() }.distinct().count() >= 21

    private fun bearing(point: Point): Vec {
        val x = (point.x - intrinsics.cx) / intrinsics.fx
        val y = (intrinsics.cy - point.y) / intrinsics.fy
        return Vec(cos(angle) * x - sin(angle) * y, sin(angle) * x + cos(angle) * y, -1.0).normalized()
    }

    private fun addEdge(from: Int, to: Int, kind: String, pairs: List<Pair<Point, Point>>) {
        attemptedPairs++
        matches += pairs.size
        if (pairs.size < 16) return
        val rays = pairs.map { bearing(it.first) to bearing(it.second) }
        val estimate = refiner.estimateRotation(rays.map { it.first }, rays.map { it.second }, from * 1009 + to) ?: return
        val initial = nodes[to].pose.conjugate().multiply(nodes[from].pose)
        if (estimate.inliers.size < pairs.size * .45 || distance(initial, estimate.rotation) > 8) return
        inliers += estimate.inliers.size
        val weight = estimate.inliers.size.coerceAtMost(48)
        val stride = ((estimate.inliers.size + 23) / 24).coerceAtLeast(1)
        val residualSamples = estimate.inliers.filterIndexed { index, _ -> index % stride == 0 }.map(rays::get)
        edges += Edge(RelativeConstraint(from, to, estimate.rotation, weight), kind, residualSamples)
    }

    fun report(): Map<String, Any?> {
        val initial = nodes.map { it.pose }
        val refined = if (edges.isEmpty()) initial else refiner.optimizeConstraints(initial, edges.map { it.constraint })
        val before = residual(initial)
        val after = residual(refined)
        val accepted = after != null && before != null && after <= before &&
            initial.indices.all { distance(initial[it], refined[it]) < 8.0 }
        val output = if (accepted) refined else initial
        val loop = edges.filter { it.kind == "loop_orb" }
        return mapOf(
            "status" to if (accepted) "refined" else "insufficient_or_rejected_visual_constraints",
            "nodes" to nodes.size,
            "pairsEvaluated" to attemptedPairs,
            "pairsAccepted" to edges.size,
            "pairsRejected" to attemptedPairs - edges.size,
            "visualCorrespondencesAccepted" to inliers,
            "visualCorrespondencesRejected" to matches - inliers,
            "temporalEdges" to edges.count { it.kind == "temporal_lk" },
            "crossRingEdges" to edges.count { it.kind == "cross_ring_orb" },
            "loopEdges" to loop.size,
            "components" to components(),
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

    private fun components(): List<Int> {
        val parents = IntArray(nodes.size) { it }
        fun root(index: Int): Int {
            var i = index
            while (parents[i] != i) i = parents[i]
            return i
        }
        for (edge in edges) parents[root(edge.constraint.to)] = root(edge.constraint.from)
        return nodes.indices.groupingBy { root(it) }.eachCount().values.sortedDescending()
    }

    override fun close() {
        previousImage.release()
        currentImage.release()
        landmarks.forEach { it.descriptors.release() }
        orb.clear()
        matcher.clear()
    }
}
