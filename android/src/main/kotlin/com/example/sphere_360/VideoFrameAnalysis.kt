package com.example.sphere_360

import android.graphics.ImageFormat
import android.graphics.Rect
import android.graphics.YuvImage
import android.media.Image
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaExtractor
import android.media.MediaFormat
import android.os.Debug
import android.os.SystemClock
import com.example.sphere_360.SpherePoseRefiner.Quaternion
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import org.opencv.android.OpenCVLoader
import java.io.File
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.abs

internal class VideoFrameAnalysis {
    private val main = android.os.Handler(android.os.Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private val active = AtomicBoolean()
    private val cancelled = AtomicBoolean()

    fun analyze(directory: File, progress: (Double) -> Unit, result: MethodChannel.Result, compose: Boolean = false) {
        if (!active.compareAndSet(false, true)) {
            result.error("VIDEO_ANALYSIS_BUSY", "Já existe uma análise de vídeo em andamento.", null)
            return
        }
        cancelled.set(false)
        worker.execute {
            try {
                val report = run(directory, progress, compose)
                main.post {
                    active.set(false)
                    result.success(report)
                }
            } catch (error: Exception) {
                main.post {
                    active.set(false)
                    result.error(
                        if (cancelled.get()) "VIDEO_ANALYSIS_CANCELLED" else "VIDEO_ANALYSIS_ERROR",
                        error.message,
                        null,
                    )
                }
            }
        }
    }

    fun cancel() { cancelled.set(true) }

    fun dispose() {
        cancel()
        worker.shutdown()
    }

    private data class Orientation(val time: Long, val quaternion: Quaternion)
    private data class Gyroscope(val time: Long, val speed: Double)
    private data class VideoPts(val time: Long, val exposureStart: Long?, val exposureCenter: Long?)
    private data class Metrics(val sharpness: Double, val clipping: Double, val features: Double)

    private fun run(directory: File, progress: (Double) -> Unit, compose: Boolean): Map<String, Any?> {
        val started = SystemClock.elapsedRealtime()
        val manifest = JSONObject(File(directory, "session.json").readText())
        require(manifest.optString("captureMode") == "video") { "Sessão de vídeo inválida." }
        if (compose) require(manifest.optBoolean("coverageComplete")) {
            "A composição precisa de uma captura completa com geometria e sincronização verificadas."
        }
        val captureReport = JSONObject(File(directory, "video_capture_report.json").readText())
        val comparable = captureReport.optBoolean("synchronizationReliable")
        val calibration = JSONObject(File(directory, "camera_calibration_report.json").readText())
            .optJSONObject("videoCalibration")
        val h = calibration?.optDouble("horizontalFov") ?: Double.NaN
        val v = calibration?.optDouble("verticalFov") ?: Double.NaN
        val radius = (minOf(h, v) / 2 - 4).takeIf { it.isFinite() && it > 0 && captureReport.optBoolean("geometryStable") }
        val pts = File(directory, "video_pts.ndjson").useLines { lines ->
            lines.map { JSONObject(it) }.map {
                VideoPts(it.getLong("ptsUs"), it.longOrNull("sensorTimestampNanos"), it.longOrNull("centerExposureNanos"))
            }.toList()
        }
        val videoFile = File(directory, "capture.mp4")
        val containerPts = readContainerPts(videoFile)
        val timeline = VideoContainerTimeline(pts.map { it.time }, containerPts)
        val timelineDiagnostics = mapOf(
            "encoderFrames" to pts.size,
            "containerSamples" to containerPts.size,
            "containerTimelineVerified" to timeline.valid,
            "maxContainerPtsOffsetUs" to timeline.maxOffsetUs,
            "maxContainerIntervalErrorUs" to timeline.maxIntervalErrorUs,
        )
        val orientations = ArrayList<Orientation>()
        val gyroscope = ArrayList<Gyroscope>()
        File(directory, "sensors.ndjson").forEachLine {
            val item = JSONObject(it)
            val time = item.getLong("timestampNanos")
            if (item.getString("type") == "orientation") {
                orientations += Orientation(time, Quaternion(item.getDouble("w"), item.getDouble("x"),
                    item.getDouble("y"), item.getDouble("z")).normalized())
            } else gyroscope += Gyroscope(time, item.getDouble("angularVelocityDegreesPerSecond"))
        }
        orientations.sortBy { it.time }
        gyroscope.sortBy { it.time }
        val gyroSpeeds = gyroscope.map { VideoSensorConfidence.Speed(it.time, it.speed) }
        var previousGraphTime: Long? = null
        var previousGraphPose: Quaternion? = null
        val exposure = HashMap<Long, Long>()
        val readout = HashMap<Long, Long>()
        File(directory, "camera_frames.ndjson").forEachLine {
            val item = JSONObject(it)
            val timestamp = item.getLong("sensorTimestampNanos")
            item.longOrNull("exposureNanos")?.let { exposure[timestamp] = it }
            item.longOrNull("rollingShutterSkewNanos")?.let { readout[timestamp] = it }
        }
        val select = VideoKeyframeSelection(radius)
        val luma = IntArray(320 * 180)
        var decoded = 0
        var analyzed = 0
        var synchronized = 0
        var unmatched = 0
        val decodedSamples = java.util.BitSet(pts.size)
        val readoutRotation = ArrayList<Double>()
        var previousAnalysis = -1L
        var reportProgress = -1L
        var peakNativeHeap = Debug.getNativeHeapAllocatedSize()
        val intrinsics = calibration?.optJSONArray("videoIntrinsics")
        val profile = manifest.optJSONObject("profile")
        val width = profile?.optInt("width") ?: 0
        val height = profile?.optInt("height") ?: 0
        val sensorOrientation = profile?.optInt("sensorOrientation", -1) ?: -1
        val ringPitches = manifest.optJSONArray("targetPitches")
        // Existing report selects audit rows only; it never supplies new constraints.
        val auditPairs = runCatching {
            val previous = JSONObject(File(directory, "pose_graph_report.json").readText())
            val accepted = previous.optJSONArray("edgeDiagnostics")
            val temporal = HashSet<Pair<Int, Int>>()
            val cross = HashSet<Pair<Int, Int>>()
            for (i in 0 until (accepted?.length() ?: 0)) {
                val e = accepted!!.getJSONObject(i)
                val pair = e.getInt("from") to e.getInt("to")
                if (e.getString("kind").startsWith("temporal")) temporal += pair
                if (e.getString("kind") == "cross_ring_orb") cross += pair
            }
            ((0 until (previous.optInt("nodes")-1).coerceAtLeast(0)).map { it to it+1 }.filter { it !in temporal }.take(128) + cross).toSet()
        }.getOrDefault(emptySet())
        val graph = if (comparable && radius != null && intrinsics?.length() == 4 &&
            width > 0 && height > 0 && sensorOrientation in listOf(0, 90, 180, 270) &&
            OpenCVLoader.initLocal()) {
            VideoPoseGraph(SpherePoseRefiner.Intrinsics(
                intrinsics.getDouble(0) * 320 / width, intrinsics.getDouble(1) * 180 / height,
                intrinsics.getDouble(2) * 320 / width, intrinsics.getDouble(3) * 180 / height,
            ), sensorOrientation, List(ringPitches?.length() ?: 0) { ringPitches!!.getDouble(it) }, auditPairs)
        } else null
        val decodeStart = SystemClock.elapsedRealtime()
        var replayData: Map<String, Any?>? = null
        val poseReport = try {
            decode(videoFile) { timestamp, imageProvider ->
                decoded++
                val sample = timeline.encoderIndex(timestamp)
                val frame = if (sample != null && !decodedSamples.get(sample)) {
                    decodedSamples.set(sample)
                    pts[sample]
                } else {
                    unmatched++
                    null
                }
                if (previousAnalysis >= 0 && timestamp - previousAnalysis < 82_000) return@decode
                previousAnalysis = timestamp
                val time = frame?.exposureCenter?.takeIf { comparable }
                val orientation = time?.let { orientationAt(orientations, it) }
                val speed = time?.let { speedAt(gyroscope, it) }
                val exposureTime = exposure[frame?.exposureStart]
                val metrics = imageProvider().use { image ->
                    // Intrinsics describe the encoded image; reject an unexpected decoder crop
                    // rather than silently applying a mismatched principal point.
                    check(image.cropRect.left == 0 && image.cropRect.top == 0 &&
                        image.cropRect.width() == width && image.cropRect.height() == height) {
                        "Crop do decoder diverge da calibração do vídeo."
                    }
                    val measured = metrics(image, luma)
                    if (orientation != null && graph != null) {
                        val evidence = if (previousGraphTime != null && previousGraphPose != null && time != null)
                            VideoSensorConfidence.assess(previousGraphPose!!, orientation, previousGraphTime!!, time, gyroSpeeds)
                            else emptyMap()
                        graph.add(timestamp, orientation, sampleLuma(image, 640, 360), evidence) {
                            sampleLuma(image, 1280, 720)
                        }
                        previousGraphTime = time
                        previousGraphPose = orientation
                    }
                    measured
                }
                val blur = if (speed != null && exposureTime != null) speed * exposureTime / 1e9 else null
                val skew = readout[frame?.exposureStart]
                if (speed != null && skew != null) readoutRotation += speed * skew / 1e9
                select.add(VideoFrameCandidate(timestamp, orientation, metrics.sharpness, metrics.clipping, metrics.features, blur))
                analyzed++
                if (orientation != null) synchronized++
                if (timestamp - reportProgress >= 500_000) {
                    progress((if (compose) .55 else .96) * (timestamp.toDouble() / (pts.lastOrNull()?.time ?: 1L).coerceAtLeast(1)).coerceIn(0.0, 1.0))
                    reportProgress = timestamp
                    peakNativeHeap = maxOf(peakNativeHeap, Debug.getNativeHeapAllocatedSize())
                }
            }
            check(!cancelled.get()) { "Análise cancelada." }
            val recoveryPts = graph?.temporalRecoveryPts().orEmpty()
            val recoveryStarted = SystemClock.elapsedRealtime()
            val recoveryCpuStarted = Debug.threadCpuTimeNanos()
            val recoveryProcessCpuStarted = android.os.Process.getElapsedCpuTime()
            val recoverySeen = HashSet<Long>()
            val recoveryWindows = VideoTemporalRecovery.windows(recoveryPts)
            var recoveryDecoded = 0
            if (timeline.valid && unmatched == 0 && decoded == pts.size && recoveryPts.isNotEmpty()) {
                for (window in recoveryWindows) decode(videoFile, window) { timestamp, imageProvider ->
                    recoveryDecoded++
                    if (timestamp in recoveryPts) imageProvider().use { image ->
                        check(image.cropRect.left == 0 && image.cropRect.top == 0 && image.cropRect.width() == width && image.cropRect.height() == height) {
                            "Crop do decoder diverge da calibração durante recuperação temporal."
                        }
                        recoverySeen += timestamp
                        graph!!.recoverTemporal(timestamp, sampleLuma(image, 1280, 720))
                        peakNativeHeap = maxOf(peakNativeHeap, Debug.getNativeHeapAllocatedSize())
                    }
                }
                check(!cancelled.get()) { "Análise cancelada." }
                check(recoverySeen == recoveryPts) { "O passe de recuperação não recuperou todos os PTS solicitados." }
            }
            val recoveryCost = mapOf("requestedHighResolutionFrames" to recoveryPts.size,
                "wallMs" to SystemClock.elapsedRealtime() - recoveryStarted,
                "processCpuMs" to android.os.Process.getElapsedCpuTime() - recoveryProcessCpuStarted,
                "threadCpuMs" to (Debug.threadCpuTimeNanos() - recoveryCpuStarted) / 1_000_000,
                "decoderOutputFrames" to recoveryDecoded,
                "decoderWindows" to recoveryWindows.map { mapOf("firstPtsUs" to it.first, "lastPtsUs" to it.last) },
                "decodePolicy" to "seek_previous_sync_per_window_stop_after_last_endpoint_only_requested_frames_sampled")
            val poseStart = SystemClock.elapsedRealtime()
            val diagnostics = if (unmatched != 0 || decoded != pts.size) {
                mapOf("status" to "unverified_container_timeline")
            } else graph?.let { current -> current.report().also {
                if ((it["pairsAccepted"] as? Int ?: 0) > 0) replayData = current.replayData(it)
            } }
                ?: mapOf("status" to "missing_synchronized_geometry_or_opencv")
            diagnostics + timelineDiagnostics + mapOf(
                "temporalRecoveryCost" to recoveryCost,
                "decodedFrames" to decoded,
                "unmatchedDecodedPts" to unmatched,
                "optimizationAndReportMs" to SystemClock.elapsedRealtime() - poseStart,
            )
        } finally {
            graph?.close()
        }
        val decodeMs = SystemClock.elapsedRealtime() - decodeStart
        check(!cancelled.get()) { "Análise cancelada." }
        val selection = select.finish()
        val allowComposition = timeline.valid && unmatched == 0 && decoded == pts.size && comparable
        val compositionFrames = if (allowComposition) selection.composition else emptyList()
        val report = mapOf(
            "encodedFrames" to pts.size, "decodedFrames" to decoded,
            "analyzedFrames" to analyzed, "synchronizedAnalyzedFrames" to synchronized,
            "unmatchedDecodedPts" to unmatched,
            "trackingKeyframes" to selection.tracking.size,
            "compositionCandidates" to compositionFrames.size,
            "framesUsedForComposition" to 0,
            "sampledCandidateCoveragePercent" to selection.sampledCoveragePercent.takeIf { allowComposition },
            "sampledCandidateCoverageMethod" to "conservative_inscribed_cones_in_initial_sensor_poses",
            "rollingShutterVelocityProxySamples" to readoutRotation.size,
            "meanRotationDuringReadoutDegrees" to readoutRotation.takeIf { it.isNotEmpty() }?.average(),
            "maxRotationDuringReadoutDegrees" to readoutRotation.maxOrNull(),
            "analysisMaximumRateHz" to 1_000_000.0 / 82_000,
            "decodeAndAnalysisMs" to decodeMs,
            "processingTimeMs" to SystemClock.elapsedRealtime() - started,
            "sampledProcessNativeHeapPeakBytes" to peakNativeHeap,
            "trackingSelection" to selection.tracking.map {
                mapOf("ptsUs" to it.ptsUs, "laplacianVariance" to it.laplacianVariance,
                    "exposureClippingFraction" to it.exposureClipping, "cornerFraction" to it.cornerFraction,
                    "rotationDuringExposureDegrees" to it.rotationDuringExposureDegrees,
                    "orientation" to it.orientation?.let { q -> listOf(q.w, q.x, q.y, q.z) })
            },
            "compositionPtsUs" to compositionFrames.map { it.ptsUs },
        ) + timelineDiagnostics
        if (replayData == null) {
            val oldReplay = File(directory, "pose_graph_replay.json")
            check(!oldReplay.exists() || oldReplay.delete()) { "Falha ao remover replay antigo." }
        }
        else publish(directory, "pose_graph_replay.json", checkNotNull(replayData))
        publish(directory, "pose_graph_report.json", poseReport)
        publish(directory, "keyframe_selection_report.json", report)
        if (compose) {
            check(allowComposition) {
                "Os timestamps do MP4 não puderam ser associados às exposições. " +
                    "Consulte keyframe_selection_report.json."
            }
            check(radius != null && intrinsics?.length() == 4 && width > 0 && height > 0 &&
                sensorOrientation in listOf(0, 90, 180, 270) &&
                (0..3).all { intrinsics.getDouble(it).isFinite() } &&
                intrinsics.getDouble(0) > 0 && intrinsics.getDouble(1) > 0) {
                "Calibração indispensável ausente ou inválida."
            }
            check((selection.sampledCoveragePercent ?: 0.0) >= 99.9) {
                "Cobertura geométrica insuficiente nos frames selecionados."
            }
            val visuallyValidated = poseReport["status"] == "refined" && poseReport["globallyValidated"] == true
            val poses = poseReport["poses"] as? List<*> ?: emptyList<Any>()
            val byTime = poses.filterIsInstance<Map<*, *>>().associateBy { it["ptsUs"] as Long }
            val originals = compositionFrames.associate { it.ptsUs to checkNotNull(it.orientation) }
            check(originals.values.all { q -> listOf(q.w, q.x, q.y, q.z).all { it.isFinite() } }) {
                "Orientações originais inválidas nos frames selecionados."
            }
            check(compositionFrames.size >= 2) { "Poucos frames sincronizados para compor." }
            val extractionStart = SystemClock.elapsedRealtime()
            val staging = java.nio.file.Files.createTempDirectory(directory.toPath(), ".video-frames-").toFile()
            try {
                val required = compositionFrames.map { it.ptsUs }.toHashSet()
                val rows = ArrayList<SphereReferencePanoramaGenerator.Frame>()
                val angle = Math.toRadians(-sensorOrientation.toDouble()) / 2
                val sensorToDevice = Quaternion(kotlin.math.cos(angle), 0.0, 0.0, kotlin.math.sin(angle))
                decode(videoFile) { timestamp, imageProvider ->
                    if (timestamp !in required) return@decode
                    val original = originals.getValue(timestamp)
                    val orientation = if (visuallyValidated) {
                        val q = checkNotNull(byTime[timestamp]?.get("quaternion") as? List<*>)
                        Quaternion(q[0] as Double, q[1] as Double, q[2] as Double, q[3] as Double)
                    } else original
                    val pose = orientation.multiply(sensorToDevice)
                    val target = File(staging, "$timestamp.jpg")
                    val (w, h) = imageProvider().use { image -> extractJpeg(image, target) }
                    val scaleX = w.toDouble() / width
                    val scaleY = h.toDouble() / height
                    val k = checkNotNull(intrinsics)
                    rows += SphereReferencePanoramaGenerator.Frame(target,
                        SphereReferencePanoramaGenerator.Quaternion(pose.w, pose.x, pose.y, pose.z),
                        SphereReferencePanoramaGenerator.K(k.getDouble(0) * scaleX, k.getDouble(1) * scaleY,
                            k.getDouble(2) * scaleX, k.getDouble(3) * scaleY))
                    progress(.55 + .12 * rows.size / required.size)
                }
                check(!cancelled.get()) { "Composição cancelada." }
                check(rows.size == required.size) { "O segundo passe não recuperou todos os PTS selecionados." }
                val extractionMs = SystemClock.elapsedRealtime() - extractionStart
                val panorama = VideoPanoramaComposer().compose(directory, rows,
                    visuallyValidated = visuallyValidated, visualStatus = poseReport["status"].toString(),
                    checkCancelled = { check(!cancelled.get()) { "Composição cancelada." } },
                    progress = { progress(.67 + .33 * it) })
                publish(directory, "keyframe_selection_report.json", report + mapOf(
                    "framesUsedForComposition" to panorama["framesUsedForComposition"],
                    "compositionFrameExtractionMs" to extractionMs,
                ))
                return panorama
            } finally {
                staging.deleteRecursively()
                File(directory, "panorama.pending.jpg").delete()
            }
        }
        progress(1.0)
        return mapOf("analyzedFrames" to analyzed, "decodedFrames" to decoded,
            "trackingKeyframes" to selection.tracking.size, "compositionCandidates" to compositionFrames.size)
    }

    private fun publish(directory: File, name: String, data: Map<String, Any?>) {
        val temporary = File(directory, "$name.tmp")
        temporary.writeText(JSONObject(data).toString(2))
        check(temporary.renameTo(File(directory, name))) { "Falha ao salvar $name." }
    }

    private fun readContainerPts(file: File): List<Long> {
        val extractor = MediaExtractor()
        try {
            extractor.setDataSource(file.path)
            extractor.selectTrack(videoTrack(extractor))
            val timestamps = ArrayList<Long>()
            while (!cancelled.get()) {
                val timestamp = extractor.sampleTime
                if (timestamp < 0) break
                timestamps += timestamp
                if (!extractor.advance()) break
            }
            check(!cancelled.get()) { "Análise cancelada." }
            return timestamps
        } finally {
            extractor.release()
        }
    }

    private fun videoTrack(extractor: MediaExtractor): Int =
        (0 until extractor.trackCount).first { index ->
            extractor.getTrackFormat(index).getString(MediaFormat.KEY_MIME)?.startsWith("video/") == true
        }

    private fun decode(file: File, window: LongRange? = null, onFrame: (Long, () -> Image) -> Unit) {
        val extractor = MediaExtractor()
        var decoder: MediaCodec? = null
        try {
            extractor.setDataSource(file.path)
            val track = videoTrack(extractor)
            extractor.selectTrack(track)
            if (window != null) extractor.seekTo(window.first, MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
            val format = extractor.getTrackFormat(track)
            format.setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420Flexible)
            val codec = MediaCodec.createDecoderByType(checkNotNull(format.getString(MediaFormat.KEY_MIME)))
            decoder = codec
            codec.configure(format, null, null, 0)
            codec.start()
            val info = MediaCodec.BufferInfo()
            var inputEnded = false
            var deadline = SystemClock.elapsedRealtime() + 5000
            while (!cancelled.get()) {
                if (!inputEnded) {
                    val index = codec.dequeueInputBuffer(5_000)
                    if (index >= 0) {
                        val buffer = checkNotNull(codec.getInputBuffer(index))
                        val count = extractor.readSampleData(buffer, 0)
                        inputEnded = count < 0
                        codec.queueInputBuffer(index, 0, count.coerceAtLeast(0), extractor.sampleTime.coerceAtLeast(0),
                            if (inputEnded) MediaCodec.BUFFER_FLAG_END_OF_STREAM else 0)
                        if (!inputEnded) extractor.advance()
                    }
                }
                val index = codec.dequeueOutputBuffer(info, 5_000)
                if (index >= 0) {
                    try {
                        if (info.size > 0 && window != null && info.presentationTimeUs > window.last) return
                        if (info.size > 0) onFrame(info.presentationTimeUs) {
                            checkNotNull(codec.getOutputImage(index)) { "O decoder não expôs uma imagem YUV." }
                        }
                    } finally {
                        codec.releaseOutputBuffer(index, false)
                    }
                    if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) return
                    deadline = SystemClock.elapsedRealtime() + 5000
                }
                check(SystemClock.elapsedRealtime() < deadline) { "O decoder deixou de produzir frames." }
            }
        } finally {
            decoder?.let { runCatching { it.stop() }; it.release() }
            extractor.release()
        }
    }

    private fun extractJpeg(image: Image, file: File): Pair<Int, Int> {
        check(image.format == ImageFormat.YUV_420_888) { "Formato de saída YUV inesperado." }
        val clip = image.cropRect
        val width = clip.width() and -2
        val height = ((width.toLong() * clip.height() / clip.width()).toInt()) and -2
        check(width >= 2 && height >= 2)
        val nv21 = ByteArray(width * height * 3 / 2)
        val yPlane = image.planes[0]
        val uPlane = image.planes[1]
        val vPlane = image.planes[2]
        val yBuffer = yPlane.buffer
        val uBuffer = uPlane.buffer
        val vBuffer = vPlane.buffer
        for (y in 0 until height) {
            val sourceY = clip.top + y * clip.height() / height
            val row = yBuffer.position() + sourceY * yPlane.rowStride
            for (x in 0 until width) {
                val sourceX = clip.left + x * clip.width() / width
                nv21[y * width + x] = yBuffer.get(row + sourceX * yPlane.pixelStride)
                if (x % 2 == 0 && y % 2 == 0) {
                    val p = width * height + y / 2 * width + x
                    nv21[p] = vBuffer.get(vBuffer.position() + sourceY / 2 * vPlane.rowStride + sourceX / 2 * vPlane.pixelStride)
                    nv21[p + 1] = uBuffer.get(uBuffer.position() + sourceY / 2 * uPlane.rowStride + sourceX / 2 * uPlane.pixelStride)
                }
            }
        }
        file.outputStream().use {
            check(YuvImage(nv21, ImageFormat.NV21, width, height, null)
                .compressToJpeg(Rect(0, 0, width, height), 94, it)) { "Falha ao extrair o frame selecionado." }
        }
        return width to height
    }

    private fun sampleLuma(image: Image, width: Int, height: Int): ByteArray {
        val crop = image.cropRect
        val plane = image.planes[0]
        val buffer = plane.buffer
        val origin = buffer.position()
        return ByteArray(width * height) { i ->
            val y = crop.top + (i / width) * crop.height() / height
            val x = crop.left + (i % width) * crop.width() / width
            buffer.get(origin + y * plane.rowStride + x * plane.pixelStride)
        }
    }

    private fun metrics(image: Image, luma: IntArray): Metrics {
        check(image.format == ImageFormat.YUV_420_888) { "Formato de saída YUV inesperado." }
        val crop = image.cropRect
        val plane = image.planes[0]
        val buffer = plane.buffer
        val rowStride = plane.rowStride
        val pixelStride = plane.pixelStride
        val origin = buffer.position()
        var clipped = 0
        for (y in 0 until 180) {
            val row = origin + (crop.top + y * crop.height() / 180) * rowStride
            for (x in 0 until 320) {
                val value = buffer.get(row + (crop.left + x * crop.width() / 320) * pixelStride).toInt() and 255
                luma[y * 320 + x] = value
                if (value <= 19 || value >= 232) clipped++
            }
        }
        var square = 0.0
        var sum = 0.0
        var corners = 0
        var total = 0
        for (y in 2 until 178 step 2) for (x in 2 until 318 step 2) {
            val i = y * 320 + x
            val left = luma[i - 1]
            val right = luma[i + 1]
            val top = luma[i - 320]
            val bottom = luma[i + 320]
            val laplacian = (left + right + top + bottom - 4 * luma[i]).toDouble()
            square += laplacian * laplacian
            sum += laplacian
            if (abs(left - right) + abs(top - bottom) > 28) {
                val verticalChange = abs((luma[i - 321] - luma[i - 319]) - (luma[i + 319] - luma[i + 321]))
                val horizontalChange = abs((luma[i - 321] - luma[i + 319]) - (luma[i - 319] - luma[i + 321]))
                if (verticalChange > 12 && horizontalChange > 12) corners++
            }
            total++
        }
        return Metrics(square / total - (sum / total) * (sum / total), clipped.toDouble() / luma.size,
            corners.toDouble() / total)
    }

    private fun JSONObject.longOrNull(key: String): Long? = if (isNull(key)) null else getLong(key)

    private fun orientationAt(orientations: List<Orientation>, time: Long): Quaternion? {
        val index = orientations.binarySearchBy(time) { it.time }
        if (index >= 0) return orientations[index].quaternion
        val next = -index - 1
        val before = orientations.getOrNull(next - 1) ?: return null
        val after = orientations.getOrNull(next) ?: return null
        val gap = after.time - before.time
        if (gap !in 1..80_000_000) return null
        return Quaternion.slerp(before.quaternion, after.quaternion, (time - before.time).toDouble() / gap).normalized()
    }

    private fun speedAt(gyroscope: List<Gyroscope>, time: Long): Double? {
        val index = gyroscope.binarySearchBy(time) { it.time }
        if (index >= 0) return gyroscope[index].speed
        val next = -index - 1
        val nearest = listOfNotNull(gyroscope.getOrNull(next - 1), gyroscope.getOrNull(next))
            .minByOrNull { abs(it.time - time) } ?: return null
        return nearest.speed.takeIf { abs(nearest.time - time) <= 50_000_000 }
    }
}
