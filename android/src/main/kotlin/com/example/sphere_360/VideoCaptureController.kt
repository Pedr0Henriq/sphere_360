package com.example.sphere_360

import android.content.Context
import android.hardware.SensorManager
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CameraMetadata
import android.hardware.camera2.CaptureRequest
import android.hardware.camera2.CaptureResult
import android.hardware.camera2.TotalCaptureResult
import android.hardware.camera2.params.OutputConfiguration
import android.hardware.camera2.params.SessionConfiguration
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.SystemClock
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import org.json.JSONObject
import java.io.BufferedWriter
import java.io.File
import java.util.TreeMap
import kotlin.math.abs

internal class VideoCaptureController(
    context: Context,
    private val registry: TextureRegistry,
) : EventChannel.StreamHandler {
    private val manager = context.getSystemService(Context.CAMERA_SERVICE) as CameraManager
    private val sensors = context.getSystemService(Context.SENSOR_SERVICE) as SensorManager
    private val profiles = VideoCameraProfiles(manager)
    private val main = Handler(Looper.getMainLooper())
    private val thread = HandlerThread("Sphere360Video").apply { start() }
    private val worker = Handler(thread.looper)
    private var sink: EventChannel.EventSink? = null
    private var active: Capture? = null

    override fun onListen(arguments: Any?, events: EventChannel.EventSink) { sink = events }
    override fun onCancel(arguments: Any?) { sink = null }

    fun inspect(result: MethodChannel.Result) {
        worker.post {
            try {
                val inventory = profiles.inspect(null)
                main.post { result.success(inventory.cameras) }
            } catch (error: Exception) {
                fail(result, error)
            }
        }
    }

    fun open(cameraId: String?, result: MethodChannel.Result) {
        val producer = registry.createSurfaceProducer()
        worker.post {
            if (active != null) {
                main.post { producer.release() }
                fail(result, IllegalStateException("Uma sessão de vídeo já está aberta."))
                return@post
            }
            val capture = Capture(producer, result)
            active = capture
            try {
                capture.inventory = profiles.inspect(cameraId)
                capture.tryNext()
            } catch (error: Exception) {
                capture.abort(error)
            }
        }
    }

    fun begin(path: String, result: MethodChannel.Result) = dispatch(result) { begin(path, result) }

    fun finish(result: MethodChannel.Result) = dispatch(result) { finish(result) }

    fun close(result: MethodChannel.Result? = null) {
        worker.post {
            active?.abort(IllegalStateException("Captura cancelada."), notify = false)
            result?.let { main.post { it.success(null) } }
        }
    }

    fun dispose() {
        close()
        thread.quitSafely()
    }

    private fun dispatch(result: MethodChannel.Result, action: Capture.() -> Unit) {
        worker.post {
            val capture = active
            if (capture == null) {
                fail(result, IllegalStateException("Sessão de vídeo indisponível."))
                return@post
            }
            try {
                capture.action()
            } catch (error: Exception) {
                fail(result, error)
            }
        }
    }

    private fun fail(result: MethodChannel.Result, error: Exception) {
        main.post { result.error("VIDEO_CAPTURE_ERROR", error.message, null) }
    }

    fun analysisProgress(fraction: Double) = emit(mapOf("type" to "analysis", "fraction" to fraction))

    private fun emit(data: Map<String, Any?>) { main.post { sink?.success(data) } }

    private inner class Capture(
        private val producer: TextureRegistry.SurfaceProducer,
        private var openResult: MethodChannel.Result?,
    ) {
        lateinit var inventory: VideoCameraProfiles.Inventory
        private lateinit var profile: VideoCameraProfiles.Profile
        private var candidate = 0
        private val unavailableCameras = HashSet<String>()
        private val attempts = mutableListOf<Map<String, Any?>>()
        private var camera: CameraDevice? = null
        private var session: CameraCaptureSession? = null
        private var encoder: VideoEncoder? = null
        private var latestPreview: TotalCaptureResult? = null
        private var previewCalibration: Map<String, Any?>? = null
        private var calibration: Map<String, Any?>? = null
        private var stableCalibration = true
        private var activePhysicalId: String? = null
        private var directory: File? = null
        private var frameLog: BufferedWriter? = null
        private var sensorLog: VideoSensorLog? = null
        private var finishResult: MethodChannel.Result? = null
        private var recording = false
        private var startNanos = 0L
        private var captureFailures = 0
        private var observedStabilization = false
        private var drainIndex = 0
        private val frames = TreeMap<Long, Long>()
        private val stageTimeout = Runnable {
            if (openResult != null) {
                tryNext(IllegalStateException("Timeout ao configurar preview e encoder."), camera == null)
            }
        }
        private val finishTimeout = Runnable {
            if (finishResult != null) abort(IllegalStateException("A câmera não concluiu os frames pendentes."))
        }
        private val durationLimit = Runnable {
            if (recording) {
                emit(mapOf("type" to "limit"))
                // Keep the in-flight window bounded if the Flutter view is gone.
                worker.postDelayed({ if (recording && finishResult == null) abort(IllegalStateException("Limite de duração atingido.")) }, 5000)
            }
        }
        private val drainTask = object : Runnable {
            override fun run() {
                if (!recording) return
                try {
                    sensorLog?.failure?.let { throw it }
                    encoder?.drain()
                    publishEncoded()
                    worker.postDelayed(this, 12)
                } catch (error: Exception) {
                    abort(error)
                }
            }
        }

        private val explicitSensorBase get() = Build.VERSION.SDK_INT >= 33
        private val realtime get() = profile.camera[CameraCharacteristics.SENSOR_INFO_TIMESTAMP_SOURCE] ==
            CameraMetadata.SENSOR_INFO_TIMESTAMP_SOURCE_REALTIME

        fun tryNext(error: Exception? = null, rejectCamera: Boolean = false) {
            if (active !== this) return
            worker.removeCallbacks(stageTimeout)
            if (error != null) attempts += profile.description() + ("error" to error.message)
            if (rejectCamera) unavailableCameras += profile.id
            closeStreams()
            while (candidate < inventory.profiles.size && inventory.profiles[candidate].id in unavailableCameras) candidate++
            if (candidate >= inventory.profiles.size) {
                val reason = attempts.lastOrNull()?.get("error") ?: "nenhum perfil AVC de pelo menos 720p"
                abort(IllegalStateException("Nenhuma configuração de vídeo abriu: $reason"))
                return
            }
            profile = inventory.profiles[candidate++]
            val token = candidate
            try {
                encoder = VideoEncoder(profile)
                main.post {
                    try {
                        producer.setSize(profile.preview.width, profile.preview.height)
                        val surface = producer.surface
                        worker.post {
                            if (active === this && candidate == token) openCamera(surface, token)
                        }
                    } catch (error: Exception) {
                        worker.post { if (active === this && candidate == token) tryNext(error) }
                    }
                }
                worker.postDelayed(stageTimeout, 5000)
            } catch (error: Exception) {
                worker.post { if (active === this && candidate == token) tryNext(error) }
            }
        }

        private fun openCamera(surface: android.view.Surface, token: Int) {
            fun valid() = active === this && candidate == token
            fun cameraLost(error: Exception) {
                if (!valid()) return
                if (openResult != null) tryNext(error, camera == null) else abort(error)
            }
            try {
                manager.openCamera(profile.id, object : CameraDevice.StateCallback() {
                    override fun onOpened(device: CameraDevice) {
                        if (!valid()) { device.close(); return }
                        camera = device
                        val callback = object : CameraCaptureSession.StateCallback() {
                            override fun onConfigured(configured: CameraCaptureSession) {
                                if (!valid()) { configured.close(); return }
                                session = configured
                                try {
                                    val preview = request(device).apply { addTarget(surface) }.build()
                                    configured.setRepeatingRequest(preview, frameCallback, worker)
                                } catch (error: Exception) {
                                    cameraLost(error)
                                }
                            }

                            override fun onConfigureFailed(configured: CameraCaptureSession) {
                                configured.close()
                                cameraLost(IllegalStateException("A HAL rejeitou preview e encoder simultâneos."))
                            }

                            override fun onReady(configured: CameraCaptureSession) {
                                if (configured === session && finishResult != null) finalizeRecording()
                            }
                        }
                        try {
                            val input = checkNotNull(encoder).surface
                            if (Build.VERSION.SDK_INT >= 33) {
                                val output = OutputConfiguration(input).apply {
                                    timestampBase = OutputConfiguration.TIMESTAMP_BASE_SENSOR
                                    if (Build.VERSION.SDK_INT >= 34 && isReadoutTimestampEnabled) {
                                        setReadoutTimestampEnabled(false)
                                    }
                                }
                                device.createCaptureSession(SessionConfiguration(
                                    SessionConfiguration.SESSION_REGULAR,
                                    listOf(OutputConfiguration(surface), output),
                                    { worker.post(it) }, callback,
                                ))
                            } else {
                                @Suppress("DEPRECATION")
                                device.createCaptureSession(listOf(surface, input), callback, worker)
                            }
                        } catch (error: Exception) {
                            cameraLost(error)
                        }
                    }

                    override fun onDisconnected(device: CameraDevice) {
                        device.close()
                        cameraLost(IllegalStateException("Câmera desconectada."))
                    }

                    override fun onError(device: CameraDevice, error: Int) {
                        device.close()
                        cameraLost(IllegalStateException("Câmera Camera2 retornou $error."))
                    }
                }, worker)
            } catch (error: Exception) {
                cameraLost(error)
            }
        }

        private fun request(device: CameraDevice): CaptureRequest.Builder =
            device.createCaptureRequest(CameraDevice.TEMPLATE_RECORD).apply {
                set(CaptureRequest.CONTROL_MODE, CameraMetadata.CONTROL_MODE_AUTO)
                set(CaptureRequest.CONTROL_AE_MODE, CameraMetadata.CONTROL_AE_MODE_ON)
                set(CaptureRequest.CONTROL_AWB_MODE, CameraMetadata.CONTROL_AWB_MODE_AUTO)
                set(CaptureRequest.CONTROL_AE_TARGET_FPS_RANGE, profile.fps)
                set(CaptureRequest.CONTROL_VIDEO_STABILIZATION_MODE, CameraMetadata.CONTROL_VIDEO_STABILIZATION_MODE_OFF)
                set(CaptureRequest.LENS_OPTICAL_STABILIZATION_MODE, CameraMetadata.LENS_OPTICAL_STABILIZATION_MODE_OFF)
                set(CaptureRequest.CONTROL_EFFECT_MODE, CameraMetadata.CONTROL_EFFECT_MODE_OFF)
                set(CaptureRequest.SCALER_CROP_REGION, profile.camera[CameraCharacteristics.SENSOR_INFO_ACTIVE_ARRAY_SIZE])
                if (Build.VERSION.SDK_INT >= 30 && profile.camera[CameraCharacteristics.CONTROL_ZOOM_RATIO_RANGE] != null) {
                    set(CaptureRequest.CONTROL_ZOOM_RATIO, 1f)
                }
                val af = profile.camera[CameraCharacteristics.CONTROL_AF_AVAILABLE_MODES]
                if (af?.contains(CameraMetadata.CONTROL_AF_MODE_CONTINUOUS_VIDEO) == true) {
                    set(CaptureRequest.CONTROL_AF_MODE, CameraMetadata.CONTROL_AF_MODE_CONTINUOUS_VIDEO)
                }
            }

        private val frameCallback = object : CameraCaptureSession.CaptureCallback() {
            override fun onCaptureCompleted(
                source: CameraCaptureSession,
                request: CaptureRequest,
                result: TotalCaptureResult,
            ) {
                if (source !== session) return
                try {
                    if (request.tag != RECORD_TAG) {
                        latestPreview = result
                        val pending = openResult ?: return
                        val fieldOfView = VideoCameraProfiles.calibration(profile.camera, profile.video, result)
                        val width = fieldOfView["horizontalFov"] as? Double
                        val height = fieldOfView["verticalFov"] as? Double
                        if (width == null || height == null || minOf(width, height) < 34.0) {
                            tryNext(IllegalStateException("A geometria do stream de vídeo é insuficiente."))
                            return
                        }
                        previewCalibration = fieldOfView
                        worker.removeCallbacks(stageTimeout)
                        openResult = null
                        val data = profile.description() + mapOf(
                            "textureId" to producer.id(),
                            "handlesCropAndRotation" to producer.handlesCropAndRotation(),
                            "fieldOfView" to fieldOfView,
                            "explicitSensorTimestampBase" to explicitSensorBase,
                            "realtimeSensorTimestamp" to realtime,
                        )
                        main.post { pending.success(data) }
                    } else {
                        logFrame(result)
                    }
                } catch (error: Exception) {
                    abort(error)
                }
            }

            override fun onCaptureFailed(source: CameraCaptureSession, request: CaptureRequest, failure: android.hardware.camera2.CaptureFailure) {
                if (source === session && request.tag == RECORD_TAG) captureFailures++
            }
        }

        fun begin(path: String, result: MethodChannel.Result) {
            check(openResult == null && directory == null) { "A câmera ainda não está pronta ou já está gravando." }
            val dir = File(path)
            check(dir.isDirectory && !File(dir, "capture.mp4").exists()) { "Diretório de gravação inválido." }
            val configured = checkNotNull(session)
            val preview = checkNotNull(latestPreview)
            val aeState = preview[CaptureResult.CONTROL_AE_STATE]
            val awbState = preview[CaptureResult.CONTROL_AWB_STATE]
            val aeLock = profile.camera[CameraCharacteristics.CONTROL_AE_LOCK_AVAILABLE] == true
            val awbLock = profile.camera[CameraCharacteristics.CONTROL_AWB_LOCK_AVAILABLE] == true
            check(!aeLock || aeState == null || aeState in listOf(CameraMetadata.CONTROL_AE_STATE_CONVERGED,
                CameraMetadata.CONTROL_AE_STATE_FLASH_REQUIRED, CameraMetadata.CONTROL_AE_STATE_LOCKED)) {
                "Aguarde a câmera ajustar a exposição e tente novamente."
            }
            check(!awbLock || awbState == null || awbState in listOf(CameraMetadata.CONTROL_AWB_STATE_CONVERGED,
                CameraMetadata.CONTROL_AWB_STATE_LOCKED)) { "Aguarde a câmera ajustar o balanço de branco e tente novamente." }
            val codec = checkNotNull(encoder)
            val surface = producer.surface
            val request = request(checkNotNull(camera)).apply {
                addTarget(surface)
                addTarget(codec.surface)
                setTag(RECORD_TAG)
                if (aeLock) set(CaptureRequest.CONTROL_AE_LOCK, true)
                if (awbLock) set(CaptureRequest.CONTROL_AWB_LOCK, true)
                val focus = preview[CaptureResult.LENS_FOCUS_DISTANCE]
                if (focus != null && (profile.camera[CameraCharacteristics.LENS_INFO_MINIMUM_FOCUS_DISTANCE] ?: 0f) > 0) {
                    set(CaptureRequest.CONTROL_AF_MODE, CameraMetadata.CONTROL_AF_MODE_OFF)
                    set(CaptureRequest.LENS_FOCUS_DISTANCE, focus)
                }
            }.build()
            directory = dir
            try {
                writeJson(dir, "camera_calibration_report.json", mapOf(
                    "cameras" to inventory.cameras, "selected" to profile.description(),
                    "configurationFailures" to attempts, "previewCalibration" to previewCalibration,
                ))
                codec.begin(File(dir, "capture.partial.mp4"))
                frameLog = File(dir, "camera_frames.ndjson").bufferedWriter()
                sensorLog = VideoSensorLog(sensors, worker, File(dir, "sensors.ndjson"))
                startNanos = SystemClock.elapsedRealtimeNanos()
                configured.setRepeatingRequest(request, frameCallback, worker)
                recording = true
                worker.post(drainTask)
                worker.postDelayed(durationLimit, 300_000)
                main.post { result.success(null) }
            } catch (error: Exception) {
                abort(error, notify = false)
                throw error
            }
        }

        private fun logFrame(result: TotalCaptureResult) {
            val exposureStart = result[CaptureResult.SENSOR_TIMESTAMP] ?: return
            val duration = result[CaptureResult.SENSOR_EXPOSURE_TIME]
            val skew = result[CaptureResult.SENSOR_ROLLING_SHUTTER_SKEW]
            val center = exposureStart + (duration ?: 0) / 2 + (skew ?: 0) / 2
            frames[exposureStart] = center
            val optics = VideoCameraProfiles.calibration(profile.camera, profile.video, result)
            val physicalId = if (Build.VERSION.SDK_INT >= 28) result[CaptureResult.LOGICAL_MULTI_CAMERA_ACTIVE_PHYSICAL_ID] else null
            if (calibration == null) {
                calibration = optics
                activePhysicalId = physicalId
                emit(mapOf("type" to "geometry", "fieldOfView" to optics))
            }
            if (physicalId != activePhysicalId) stableCalibration = false
            val calibrationKeys = listOf("cropRegion", "videoCrop", "distortionMode", "focalLengthMm")
            if (calibrationKeys.any { optics[it] != calibration?.get(it) }) stableCalibration = false
            val ois = result[CaptureResult.LENS_OPTICAL_STABILIZATION_MODE]
            val eis = result[CaptureResult.CONTROL_VIDEO_STABILIZATION_MODE]
            observedStabilization = observedStabilization || (ois != null && ois != 0) || (eis != null && eis != 0)
            val record = JSONObject()
                .put("frameNumber", result.frameNumber).put("sensorTimestampNanos", exposureStart)
                .put("centerExposureNanos", center)
                .put("exposureNanos", duration ?: JSONObject.NULL)
                .put("rollingShutterSkewNanos", skew ?: JSONObject.NULL)
                .put("frameDurationNanos", result[CaptureResult.SENSOR_FRAME_DURATION] ?: JSONObject.NULL)
                .put("iso", result[CaptureResult.SENSOR_SENSITIVITY] ?: JSONObject.NULL)
                .put("aeLock", result[CaptureResult.CONTROL_AE_LOCK] ?: JSONObject.NULL)
                .put("awbLock", result[CaptureResult.CONTROL_AWB_LOCK] ?: JSONObject.NULL)
                .put("afMode", result[CaptureResult.CONTROL_AF_MODE] ?: JSONObject.NULL)
                .put("focusDiopters", result[CaptureResult.LENS_FOCUS_DISTANCE] ?: JSONObject.NULL)
                .put("focalLengthMm", result[CaptureResult.LENS_FOCAL_LENGTH] ?: JSONObject.NULL)
                .put("awbGains", result[CaptureResult.COLOR_CORRECTION_GAINS]?.let {
                    org.json.JSONArray(listOf(it.red, it.greenEven, it.greenOdd, it.blue))
                } ?: JSONObject.NULL)
                .put("cropRegion", optics["cropRegion"]?.let { org.json.JSONArray(it as List<*>) } ?: JSONObject.NULL)
                .put("oisMode", ois ?: JSONObject.NULL).put("eisMode", eis ?: JSONObject.NULL)
            if (Build.VERSION.SDK_INT >= 28) {
                record.put("physicalCameraId", physicalId ?: JSONObject.NULL)
            }
            frameLog?.appendLine(record.toString())
            if (!explicitSensorBase && realtime) emit(mapOf("type" to "exposure", "timestampNanos" to center))
        }

        private fun publishEncoded() {
            if (!realtime || !explicitSensorBase) return
            val timestamps = encoder?.timestampsUs ?: return
            while (drainIndex < timestamps.size) {
                val nanos = timestamps[drainIndex] * 1000
                if (frames.isEmpty() || nanos > frames.lastKey()) break
                val match = listOfNotNull(frames.floorEntry(nanos), frames.ceilingEntry(nanos)).distinctBy { it.key }
                    .singleOrNull { abs(it.key - nanos) < 1000 }
                if (match != null) emit(mapOf("type" to "exposure", "timestampNanos" to match.value))
                drainIndex++
            }
        }

        fun finish(result: MethodChannel.Result) {
            check(recording && finishResult == null) { "Nenhuma gravação disponível para finalizar." }
            finishResult = result
            try {
                checkNotNull(session).stopRepeating()
                worker.postDelayed(finishTimeout, 3500)
            } catch (error: Exception) {
                abort(error)
            }
        }

        private fun finalizeRecording() {
            worker.removeCallbacks(finishTimeout)
            worker.removeCallbacks(drainTask)
            worker.removeCallbacks(durationLimit)
            recording = false
            val pending = checkNotNull(finishResult)
            try {
                val dir = checkNotNull(directory)
                val codec = checkNotNull(encoder)
                val sensor = checkNotNull(sensorLog)
                codec.finish()
                sensor.failure?.let { throw it }
                sensor.close()
                sensorLog = null
                frameLog?.close()
                frameLog = null
                val exposures = frames.keys.toList()
                val timestamps = codec.timestampsUs
                var matched = 0
                File(dir, "video_pts.ndjson").bufferedWriter().use { writer ->
                    for (pts in timestamps) {
                        val frame = if (explicitSensorBase) VideoTimestampMatch.find(exposures, pts) else null
                        val exposure = frame?.let { exposures[it] }
                        if (exposure != null) matched++
                        writer.appendLine(JSONObject().put("encoderPtsUs", pts)
                            .put("ptsUs", pts - timestamps.first())
                            .put("sensorTimestampNanos", exposure ?: JSONObject.NULL)
                            .put("centerExposureNanos", exposure?.let { frames[it] } ?: JSONObject.NULL).toString())
                    }
                }
                val calibrated = calibration ?: previewCalibration
                val recordRadius = minOfFov(calibrated)
                val geometryStable = stableCalibration && !observedStabilization &&
                    recordRadius != null && recordRadius >= 34.0
                val reliable = realtime && explicitSensorBase && matched == timestamps.size
                val videoReport = mapOf(
                    "profile" to profile.description(), "frameCount" to timestamps.size,
                    "matchedCameraTimestamps" to matched, "cameraResultCount" to frames.size,
                    "cameraFailures" to captureFailures,
                    "durationUs" to timestamps.last() - timestamps.first(),
                    "measuredFps" to if (timestamps.size > 1) (timestamps.size - 1) * 1e6 / (timestamps.last() - timestamps.first()) else null,
                    "orientationSamples" to sensor.orientations, "gyroscopeSamples" to sensor.gyroscopeSamples,
                    "sensorClock" to if (realtime) "elapsedRealtimeNanos" else "unknown",
                    "encoderTimestampBase" to if (explicitSensorBase) "sensor" else "platform_default_unverified",
                    "firstEncoderPtsUs" to timestamps.first(),
                    "synchronizationReliable" to reliable,
                    "geometryStable" to geometryStable,
                    "elapsedCaptureNanos" to SystemClock.elapsedRealtimeNanos() - startNanos,
                )
                writeJson(dir, "camera_calibration_report.json", mapOf(
                    "cameras" to inventory.cameras, "selected" to profile.description(),
                    "configurationFailures" to attempts, "previewCalibration" to previewCalibration,
                    "videoCalibration" to calibrated, "geometryStable" to geometryStable,
                    "stabilizationObserved" to observedStabilization,
                ))
                writeJson(dir, "video_capture_report.json", videoReport)
                check(File(dir, "capture.partial.mp4").renameTo(File(dir, "capture.mp4"))) {
                    "Não foi possível concluir o arquivo de vídeo."
                }
                finishResult = null
                release()
                main.post { pending.success(videoReport) }
            } catch (error: Exception) {
                abort(error)
            }
        }

        private fun minOfFov(calibration: Map<String, Any?>?): Double? {
            val h = calibration?.get("horizontalFov") as? Double ?: return null
            val v = calibration["verticalFov"] as? Double ?: return null
            return minOf(h, v)
        }

        fun abort(error: Exception, notify: Boolean = true) {
            val opening = openResult
            val finishing = finishResult
            openResult = null
            finishResult = null
            if (opening != null) fail(opening, error)
            if (finishing != null) fail(finishing, error)
            if (opening == null && finishing == null && notify) emit(mapOf("type" to "error", "message" to error.message))
            release()
        }

        private fun release() {
            if (active === this) active = null
            recording = false
            worker.removeCallbacks(drainTask)
            worker.removeCallbacks(stageTimeout)
            worker.removeCallbacks(finishTimeout)
            worker.removeCallbacks(durationLimit)
            closeStreams()
            sensorLog?.let { runCatching { it.close() } }
            sensorLog = null
            frameLog?.let { runCatching { it.close() } }
            frameLog = null
            main.post { producer.release() }
        }

        private fun closeStreams() {
            session?.close()
            session = null
            camera?.close()
            camera = null
            encoder?.close()
            encoder = null
        }
    }

    private companion object {
        const val RECORD_TAG = "sphere360_video"
        fun writeJson(directory: File, name: String, data: Map<String, Any?>) {
            val temporary = File(directory, "$name.tmp")
            temporary.writeText(JSONObject(data).toString(2))
            check(temporary.renameTo(File(directory, name))) { "Não foi possível salvar $name." }
        }
    }
}
