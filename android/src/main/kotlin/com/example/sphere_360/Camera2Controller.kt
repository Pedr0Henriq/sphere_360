package com.example.sphere_360

import android.content.Context
import android.graphics.ImageFormat
import android.graphics.SurfaceTexture
import android.hardware.camera2.CameraCaptureSession
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraDevice
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CameraMetadata
import android.hardware.camera2.CaptureResult
import android.hardware.camera2.CaptureFailure
import android.hardware.camera2.CaptureRequest
import android.hardware.camera2.TotalCaptureResult
import android.media.ImageReader
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.util.Size
import android.view.Surface
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.io.File
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.abs

internal class Camera2Controller(
    context: Context,
    private val textureRegistry: TextureRegistry
) {
    private val appContext = context.applicationContext
    private val cameraManager =
        appContext.getSystemService(Context.CAMERA_SERVICE) as CameraManager
    private val mainHandler = Handler(Looper.getMainLooper())
    private val stateLock = Any()

    @Volatile
    private var started = false
    private var cameraId: String? = null
    private var sensorOrientation = 0
    private var sensorTimestampSource: Int? = null
    private var continuousAfMode: Int? = null
    private var afOffSupported = false
    private var highQualityNoiseReductionSupported = false
    private var highQualityEdgeSupported = false
    private var highQualityShadingSupported = false
    private var aeLockAvailable = false
    private var awbLockAvailable = false
    @Volatile
    private var exposureLocked = false
    @Volatile
    private var lockedFocusDistance: Float? = null
    private var previewSize: Size? = null
    private var jpegSize: Size? = null

    private var producer: TextureRegistry.SurfaceProducer? = null
    private var producerSurface: Surface? = null
    private var surfaceAvailable = false

    private var cameraThread: HandlerThread? = null
    private var cameraHandler: Handler? = null
    private var camera: CameraDevice? = null
    private var session: CameraCaptureSession? = null
    private var imageReader: ImageReader? = null
    private var previewRequest: CaptureRequest? = null
    private var pendingCapture: PendingCapture? = null
    private var startResult: ResultOnce? = null
    private var startTimeout: Runnable? = null

    private val surfaceCallback = object : TextureRegistry.SurfaceProducer.Callback {
        override fun onSurfaceCreated() {
            handleSurfaceAvailable()
        }

        override fun onSurfaceAvailable() {
            handleSurfaceAvailable()
        }

        override fun onSurfaceDestroyed() {
            handleSurfaceDestroyed()
        }

        override fun onSurfaceCleanup() {
            handleSurfaceDestroyed()
        }
    }

    fun start(requestedCameraId: String, result: MethodChannel.Result) {
        synchronized(stateLock) {
            if (started) {
                result.error(
                    "CAMERA_ALREADY_STARTED",
                    "A câmera Camera2 já está inicializada.",
                    null
                )
                return
            }

            started = true
            exposureLocked = false
            lockedFocusDistance = null
            cameraId = requestedCameraId
            startResult = ResultOnce(mainHandler, result)
        }

        try {
            val newProducer = textureRegistry.createSurfaceProducer()
            newProducer.setCallback(surfaceCallback)
            producer = newProducer

            val thread = HandlerThread("Sphere360Camera2")
            thread.start()
            cameraThread = thread
            cameraHandler = Handler(thread.looper)

            val timeout = Runnable {
                if (started && startResult != null) {
                    failStart(
                        "CAMERA_START_TIMEOUT",
                        "A câmera não ficou pronta em 15 segundos."
                    )
                }
            }
            startTimeout = timeout
            mainHandler.postDelayed(timeout, START_TIMEOUT_MS)

            cameraHandler?.post {
                val currentProducer = producer
                if (currentProducer != null && currentProducer.surface.isValid) {
                    producerSurface = currentProducer.surface
                    surfaceAvailable = true
                }
                openCamera(requestedCameraId)
            }
        } catch (error: Exception) {
            failStart("CAMERA_START_ERROR", error.message)
        }
    }

    fun capture(result: MethodChannel.Result) {
        val worker = cameraHandler
        val activeSession = session
        val activeCamera = camera
        val reader = imageReader

        if (!started || worker == null || activeSession == null ||
            activeCamera == null || reader == null || !surfaceAvailable
        ) {
            result.error(
                "CAMERA_NOT_READY",
                "A câmera Camera2 ainda não está pronta.",
                null
            )
            return
        }

        if (pendingCapture != null) {
            result.error(
                "CAMERA_BUSY",
                "Já existe uma captura Camera2 em andamento.",
                null
            )
            return
        }

        val pending = PendingCapture(ResultOnce(mainHandler, result))
        pendingCapture = pending

        worker.post {
            try {
                val request = activeCamera.createCaptureRequest(
                    CameraDevice.TEMPLATE_STILL_CAPTURE
                ).apply {
                    addTarget(reader.surface)
                    producerSurface?.takeIf { it.isValid }?.let { addTarget(it) }
                    set(
                        CaptureRequest.CONTROL_MODE,
                        CameraMetadata.CONTROL_MODE_AUTO
                    )
                    set(
                        CaptureRequest.CONTROL_AE_MODE,
                        CameraMetadata.CONTROL_AE_MODE_ON
                    )
                    applyExposureLock(this)
                    applyFocusLock(this)
                    applyPreviewQuality(this)
                    set(
                        CaptureRequest.JPEG_ORIENTATION,
                        sensorOrientation
                    )
                    set(
                        CaptureRequest.JPEG_QUALITY,
                        CAPTURE_JPEG_QUALITY
                    )
                }.build()

                activeSession.capture(
                    request,
                    object : CameraCaptureSession.CaptureCallback() {
                        override fun onCaptureCompleted(
                            session: CameraCaptureSession,
                            request: CaptureRequest,
                            captureResult: TotalCaptureResult
                        ) {
                            pending.sensorTimestamp = captureResult.get(
                                CaptureResult.SENSOR_TIMESTAMP
                            )
                            pending.exposureTimeNanos = captureResult.get(
                                CaptureResult.SENSOR_EXPOSURE_TIME
                            )
                            pending.effectiveDistortionCorrectionMode =
                                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                                    captureResult.get(
                                        CaptureResult.DISTORTION_CORRECTION_MODE
                                    )
                                } else {
                                    null
                                }
                            pending.captureCompleted = true
                            val capturedFocusDistance = captureResult.get(
                                CaptureResult.LENS_FOCUS_DISTANCE
                            )
                            lockExposureAndFocusAfterFirstCapture(capturedFocusDistance)
                            completePendingCaptureIfReady()
                        }

                        override fun onCaptureFailed(
                            session: CameraCaptureSession,
                            request: CaptureRequest,
                            failure: CaptureFailure
                        ) {
                            failPendingCapture(
                                "CAPTURE_FAILED",
                                "Falha Camera2: ${failure.reason}"
                            )
                        }
                    },
                    worker
                )
            } catch (error: Exception) {
                failPendingCapture("CAPTURE_ERROR", error.message)
            }
        }
    }

    fun stop(result: MethodChannel.Result) {
        val thread: HandlerThread?
        val worker: Handler?

        synchronized(stateLock) {
            if (!started) {
                result.success(null)
                return
            }

            started = false
            startResult?.error(
                "CAMERA_STOPPED",
                "A câmera foi encerrada durante a inicialização.",
                null
            )
            startResult = null
            startTimeout?.let(mainHandler::removeCallbacks)
            startTimeout = null
            thread = cameraThread
            worker = cameraHandler
        }

        if (worker == null || thread == null) {
            releaseProducer()
            result.success(null)
            return
        }

        worker.post {
            closeCameraResources()
            mainHandler.post {
                releaseProducer()
                cameraThread = null
                cameraHandler = null
                result.success(null)
                thread.quitSafely()
            }
        }
    }

    fun dispose() {
        val worker = cameraHandler
        if (worker != null) {
            worker.post {
                closeCameraResources()
                mainHandler.post { finishDispose() }
            }
        } else {
            finishDispose()
        }
    }

    private fun finishDispose() {
        started = false
        startResult = null
        startTimeout?.let(mainHandler::removeCallbacks)
        startTimeout = null
        releaseProducer()
        cameraThread?.quitSafely()
        cameraThread = null
        cameraHandler = null
    }

    private fun openCamera(requestedCameraId: String) {
        try {
            val characteristics =
                cameraManager.getCameraCharacteristics(requestedCameraId)
            val streamMap = characteristics.get(
                CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP
            ) ?: error("Configurações de saída indisponíveis.")

            sensorOrientation = characteristics.get(
                CameraCharacteristics.SENSOR_ORIENTATION
            ) ?: 0
            sensorTimestampSource = if (
                android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.N
            ) {
                characteristics.get(
                    CameraCharacteristics.SENSOR_INFO_TIMESTAMP_SOURCE
                )
            } else {
                null
            }

            val afModes = characteristics.get(
                CameraCharacteristics.CONTROL_AF_AVAILABLE_MODES
            )?.toSet() ?: emptySet()
            val minFocusDistance = characteristics.get(
                CameraCharacteristics.LENS_INFO_MINIMUM_FOCUS_DISTANCE
            ) ?: 0f
            afOffSupported =
                afModes.contains(CaptureRequest.CONTROL_AF_MODE_OFF) &&
                    minFocusDistance > 0f
            continuousAfMode = when {
                afModes.contains(CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_VIDEO) ->
                    CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_VIDEO
                afModes.contains(CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE) ->
                    CaptureRequest.CONTROL_AF_MODE_CONTINUOUS_PICTURE
                else -> null
            }

            highQualityNoiseReductionSupported = characteristics.get(
                CameraCharacteristics.NOISE_REDUCTION_AVAILABLE_NOISE_REDUCTION_MODES
            )?.contains(CameraMetadata.NOISE_REDUCTION_MODE_HIGH_QUALITY) == true

            highQualityEdgeSupported = characteristics.get(
                CameraCharacteristics.EDGE_AVAILABLE_EDGE_MODES
            )?.contains(CameraMetadata.EDGE_MODE_HIGH_QUALITY) == true

            highQualityShadingSupported = characteristics.get(
                CameraCharacteristics.SHADING_AVAILABLE_MODES
            )?.contains(CameraMetadata.SHADING_MODE_HIGH_QUALITY) == true

            aeLockAvailable = characteristics.get(
                CameraCharacteristics.CONTROL_AE_LOCK_AVAILABLE
            ) == true

            awbLockAvailable = characteristics.get(
                CameraCharacteristics.CONTROL_AWB_LOCK_AVAILABLE
            ) == true

            val jpegSizes = streamMap.getOutputSizes(ImageFormat.JPEG)
                ?.toList()
                ?.takeIf { it.isNotEmpty() }
                ?: error("A câmera não oferece saída JPEG.")

            val previewSizes = streamMap.getOutputSizes(SurfaceTexture::class.java)
                ?.toList()
                ?.takeIf { it.isNotEmpty() }
                ?: error("A câmera não oferece saída de preview.")

            jpegSize = chooseJpegSize(jpegSizes)
            previewSize = choosePreviewSize(
                previewSizes,
                jpegSize ?: error("Tamanho JPEG indisponível.")
            )

            val selectedJpegSize = jpegSize ?: error("Tamanho JPEG indisponível.")
            imageReader = ImageReader.newInstance(
                selectedJpegSize.width,
                selectedJpegSize.height,
                ImageFormat.JPEG,
                3
            ).also { reader ->
                reader.setOnImageAvailableListener(
                    { availableReader -> onImageAvailable(availableReader) },
                    cameraHandler
                )
            }

            producer?.setSize(
                previewSize?.width ?: 1280,
                previewSize?.height ?: 720
            )

            cameraManager.openCamera(
                requestedCameraId,
                object : CameraDevice.StateCallback() {
                    override fun onOpened(device: CameraDevice) {
                        camera = device
                        configureSessionIfReady()
                    }

                    override fun onDisconnected(device: CameraDevice) {
                        device.close()
                        failStartOrNotify(
                            "CAMERA_DISCONNECTED",
                            "A câmera foi desconectada."
                        )
                    }

                    override fun onError(device: CameraDevice, error: Int) {
                        device.close()
                        failStartOrNotify(
                            "CAMERA_ERROR",
                            "Erro CameraDevice: $error"
                        )
                    }
                },
                cameraHandler
            )
        } catch (error: Exception) {
            failStart("CAMERA_OPEN_ERROR", error.message)
        }
    }

    private fun handleSurfaceAvailable() {
        cameraHandler?.post {
            if (!started) return@post
            val currentProducer = producer ?: return@post
            val surface = currentProducer.surface
            if (!surface.isValid) return@post

            previewSize?.let { size ->
                currentProducer.setSize(size.width, size.height)
            }
            producerSurface = surface
            surfaceAvailable = true
            configureSessionIfReady()
        }
    }

    private fun handleSurfaceDestroyed() {
        cameraHandler?.post {
            surfaceAvailable = false
            producerSurface = null
            session?.close()
            session = null
            previewRequest = null
            pendingCapture?.let {
                it.result.error("SURFACE_LOST", "A superfície de preview foi destruída.", null)
                pendingCapture = null
            }
        }
    }

    private fun configureSessionIfReady() {
        val device = camera ?: return
        val surface = producerSurface ?: return
        val reader = imageReader ?: return

        if (!started || !surfaceAvailable || !surface.isValid || session != null) {
            return
        }

        try {
            device.createCaptureSession(
                listOf(surface, reader.surface),
                object : CameraCaptureSession.StateCallback() {
                    override fun onConfigured(
                        configuredSession: CameraCaptureSession
                    ) {
                        if (!started || !surfaceAvailable || !surface.isValid) {
                            configuredSession.close()
                            return
                        }

                        session = configuredSession
                        startRepeatingPreview()
                        triggerInitialFocus()

                        val result = startResult
                        startResult = null
                        startTimeout?.let(mainHandler::removeCallbacks)
                        startTimeout = null
                        result?.success(
                            mapOf(
                                "textureId" to (producer?.id() ?: -1L),
                                "cameraId" to cameraId,
                                "previewWidth" to previewSize?.width,
                                "previewHeight" to previewSize?.height,
                                "jpegWidth" to jpegSize?.width,
                                "jpegHeight" to jpegSize?.height,
                                "sensorOrientation" to sensorOrientation,
                                "sensorTimestampSource" to sensorTimestampSource,
                                "handlesCropAndRotation" to (
                                    producer?.handlesCropAndRotation() == true
                                )
                            )
                        )
                    }

                    override fun onConfigureFailed(
                        failedSession: CameraCaptureSession
                    ) {
                        failedSession.close()
                        failStartOrNotify(
                            "SESSION_CONFIGURATION_FAILED",
                            "Não foi possível configurar preview e JPEG simultaneamente."
                        )
                    }
                },
                cameraHandler
            )
        } catch (error: Exception) {
            failStartOrNotify("SESSION_CONFIGURATION_ERROR", error.message)
        }
    }

    private fun startRepeatingPreview() {
        val device = camera ?: return
        val activeSession = session ?: return
        val surface = producerSurface ?: return

        try {
            val request = device.createCaptureRequest(
                CameraDevice.TEMPLATE_PREVIEW
            ).apply {
                addTarget(surface)
                set(
                    CaptureRequest.CONTROL_MODE,
                    CameraMetadata.CONTROL_MODE_AUTO
                )
                set(
                    CaptureRequest.CONTROL_AE_MODE,
                    CameraMetadata.CONTROL_AE_MODE_ON
                )
                applyFocusLock(this)
                applyExposureLock(this)
                applyPreviewQuality(this)
            }.build()

            previewRequest = request
            activeSession.setRepeatingRequest(request, null, cameraHandler)
        } catch (error: Exception) {
            failStartOrNotify("PREVIEW_ERROR", error.message)
        }
    }

    private fun triggerInitialFocus() {
        val afMode = continuousAfMode ?: return

        val device = camera ?: return
        val activeSession = session ?: return
        val surface = producerSurface ?: return

        try {
            val focusRequest = device.createCaptureRequest(
                CameraDevice.TEMPLATE_PREVIEW
            ).apply {
                addTarget(surface)
                set(
                    CaptureRequest.CONTROL_MODE,
                    CameraMetadata.CONTROL_MODE_AUTO
                )
                set(
                    CaptureRequest.CONTROL_AE_MODE,
                    CameraMetadata.CONTROL_AE_MODE_ON
                )
                set(CaptureRequest.CONTROL_AF_MODE, afMode)
                set(
                    CaptureRequest.CONTROL_AF_TRIGGER,
                    CaptureRequest.CONTROL_AF_TRIGGER_START
                )
                applyPreviewQuality(this)
            }.build()

            activeSession.capture(
                focusRequest,
                object : CameraCaptureSession.CaptureCallback() {
                    override fun onCaptureCompleted(
                        session: CameraCaptureSession,
                        request: CaptureRequest,
                        result: TotalCaptureResult
                    ) {
                        resumePreview()
                    }
                },
                cameraHandler
            )
        } catch (_: Exception) {
            // A câmera pode expor preview contínuo sem aceitar um trigger
            // explícito. O repeating request continua válido nesse caso.
        }
    }

    private fun resumePreview() {
        if (started && session != null && surfaceAvailable) {
            startRepeatingPreview()
        }
    }

    private fun lockExposureAndFocusAfterFirstCapture(focusDistance: Float?) {
        var changed = false
        if (!exposureLocked && (aeLockAvailable || awbLockAvailable)) {
            exposureLocked = true
            changed = true
        }
        if (lockedFocusDistance == null &&
            afOffSupported &&
            focusDistance != null &&
            focusDistance.isFinite() &&
            focusDistance >= 0f
        ) {
            lockedFocusDistance = focusDistance
            changed = true
        }
        if (changed) {
            resumePreview()
        }
    }

    private fun applyFocusLock(builder: CaptureRequest.Builder) {
        val focusDistance = lockedFocusDistance
        if (afOffSupported && focusDistance != null) {
            builder.set(
                CaptureRequest.CONTROL_AF_MODE,
                CaptureRequest.CONTROL_AF_MODE_OFF
            )
            builder.set(CaptureRequest.LENS_FOCUS_DISTANCE, focusDistance)
            return
        }
        continuousAfMode?.let { mode ->
            builder.set(CaptureRequest.CONTROL_AF_MODE, mode)
        }
    }

    private fun applyExposureLock(builder: CaptureRequest.Builder) {
        if (!exposureLocked) return
        if (aeLockAvailable) {
            builder.set(CaptureRequest.CONTROL_AE_LOCK, true)
        }
        if (awbLockAvailable) {
            builder.set(CaptureRequest.CONTROL_AWB_LOCK, true)
        }
    }

    private fun applyPreviewQuality(builder: CaptureRequest.Builder) {
        if (highQualityNoiseReductionSupported) {
            builder.set(
                CaptureRequest.NOISE_REDUCTION_MODE,
                CameraMetadata.NOISE_REDUCTION_MODE_HIGH_QUALITY
            )
        }
        if (highQualityEdgeSupported) {
            builder.set(
                CaptureRequest.EDGE_MODE,
                CameraMetadata.EDGE_MODE_HIGH_QUALITY
            )
        }
        if (highQualityShadingSupported) {
            builder.set(
                CaptureRequest.SHADING_MODE,
                CameraMetadata.SHADING_MODE_HIGH_QUALITY
            )
        }
    }

    private fun onImageAvailable(reader: ImageReader) {
        val pending = pendingCapture ?: run {
            reader.acquireLatestImage()?.close()
            return
        }

        try {
            reader.acquireLatestImage()?.use { image ->
                val buffer = image.planes.firstOrNull()?.buffer
                    ?: error("JPEG sem plano de dados.")
                val bytes = ByteArray(buffer.remaining())
                buffer.get(bytes)
                pending.jpegBytes = bytes
                pending.width = image.width
                pending.height = image.height
                if (pending.sensorTimestamp == null) {
                    pending.sensorTimestamp = image.timestamp.takeIf { it > 0L }
                }
            }
            completePendingCaptureIfReady()
        } catch (error: Exception) {
            failPendingCapture("IMAGE_ERROR", error.message)
        }
    }

    private fun completePendingCaptureIfReady() {
        val pending = pendingCapture ?: return
        if (!pending.captureCompleted || pending.jpegBytes == null) return

        try {
            val file = File(
                appContext.cacheDir,
                "sphere360_camera2_${System.currentTimeMillis()}.jpg"
            )
            file.writeBytes(pending.jpegBytes!!)

            pending.result.success(
                mapOf(
                    "cameraId" to cameraId,
                    "path" to file.absolutePath,
                    "width" to pending.width,
                    "height" to pending.height,
                    "sensorTimestamp" to pending.sensorTimestamp,
                    "exposureTimeNanos" to pending.exposureTimeNanos,
                    "effectiveDistortionCorrectionMode" to
                        pending.effectiveDistortionCorrectionMode
                )
            )
        } catch (error: Exception) {
            pending.result.error("FILE_ERROR", error.message, null)
        } finally {
            pendingCapture = null
        }
    }

    private fun failPendingCapture(code: String, message: String?) {
        val pending = pendingCapture ?: return
        pendingCapture = null
        pending.result.error(code, message, null)
    }

    private fun failStart(code: String, message: String?) {
        cameraHandler?.post {
            failStartOrNotify(code, message)
            closeCameraResources()
            mainHandler.post { releaseProducer() }
        } ?: run {
            startResult?.error(code, message, null)
            startResult = null
            started = false
            releaseProducer()
        }
    }

    private fun failStartOrNotify(code: String, message: String?) {
        val pendingStart = startResult
        if (pendingStart != null) {
            startResult = null
            pendingStart.error(code, message, null)
            started = false
            closeCameraResources()
            mainHandler.post { releaseProducer() }
            return
        }

        if (started) {
            started = false
            closeCameraResources()
            mainHandler.post { releaseProducer() }
        }
    }

    private fun closeCameraResources() {
        pendingCapture?.let {
            it.result.error("CAMERA_STOPPED", "A câmera foi encerrada.", null)
            pendingCapture = null
        }
        session?.close()
        session = null
        camera?.close()
        camera = null
        imageReader?.close()
        imageReader = null
        previewRequest = null
        exposureLocked = false
        lockedFocusDistance = null
        producerSurface = null
        surfaceAvailable = false
    }

    private fun releaseProducer() {
        producer?.setCallback(null)
        producer?.release()
        producer = null
        producerSurface = null
        surfaceAvailable = false
    }

    private fun chooseJpegSize(sizes: List<Size>): Size {
        val selected = selectPanoramaJpegSize(
            sizes.map { it.width to it.height },
            MAX_CAPTURE_LONG_EDGE
        )
        return sizes.firstOrNull {
            it.width == selected.first && it.height == selected.second
        } ?: sizes.first()
    }

    private fun choosePreviewSize(sizes: List<Size>, jpeg: Size): Size {
        val targetAspect = jpeg.width.toDouble() / jpeg.height.toDouble()
        val bounded = sizes.filter {
            it.width <= MAX_PREVIEW_WIDTH && it.height <= MAX_PREVIEW_HEIGHT
        }
        val candidates = if (bounded.isNotEmpty()) bounded else sizes
        val matchingAspect = candidates.filter {
            abs(it.width.toDouble() / it.height.toDouble() - targetAspect) <=
                PREVIEW_ASPECT_TOLERANCE
        }
        return (if (matchingAspect.isNotEmpty()) matchingAspect else candidates)
            .maxWithOrNull(
                compareBy<Size> { area(it) }
                    .thenByDescending { it.width }
                    .thenByDescending { it.height }
            ) ?: sizes.first()
    }

    private fun area(size: Size): Long =
        size.width.toLong() * size.height.toLong()

    private class PendingCapture(
        val result: ResultOnce
    ) {
        var jpegBytes: ByteArray? = null
        var width: Int? = null
        var height: Int? = null
        var sensorTimestamp: Long? = null
        var exposureTimeNanos: Long? = null
        var effectiveDistortionCorrectionMode: Int? = null
        var captureCompleted = false
    }

    private class ResultOnce(
        private val mainHandler: Handler,
        private val result: MethodChannel.Result
    ) {
        private val completed = AtomicBoolean(false)

        fun success(value: Any?) {
            if (!completed.compareAndSet(false, true)) return
            mainHandler.post { result.success(value) }
        }

        fun error(code: String, message: String?, details: Any?) {
            if (!completed.compareAndSet(false, true)) return
            mainHandler.post { result.error(code, message, details) }
        }
    }

    internal companion object {
        const val START_TIMEOUT_MS = 15_000L
        const val MAX_CAPTURE_LONG_EDGE = 3264
        const val CAPTURE_JPEG_QUALITY: Byte = 92
        const val MAX_PREVIEW_WIDTH = 2560
        const val MAX_PREVIEW_HEIGHT = 1440
        const val PREVIEW_ASPECT_TOLERANCE = 0.03

        /**
         * Selects a fast panorama capture size preserving the native sensor aspect
         * ratio while capping the long edge to avoid slow 12-50 MP still captures.
         */
        fun selectPanoramaJpegSize(
            sizes: List<Pair<Int, Int>>,
            maxLongEdge: Int = MAX_CAPTURE_LONG_EDGE,
            aspectTolerance: Double = PREVIEW_ASPECT_TOLERANCE
        ): Pair<Int, Int> {
            require(sizes.isNotEmpty()) { "Lista de tamanhos JPEG vazia." }
            val largest = sizes.maxBy { it.first.toLong() * it.second.toLong() }
            val nativeAspect = largest.first.toDouble() / largest.second.toDouble()
            val matchingAspect = sizes.filter { (w, h) ->
                abs(w.toDouble() / h.toDouble() - nativeAspect) <= aspectTolerance
            }
            val pool = if (matchingAspect.isNotEmpty()) matchingAspect else sizes
            val withinCap = pool.filter { (w, h) -> maxOf(w, h) <= maxLongEdge }
            if (withinCap.isNotEmpty()) {
                return withinCap.maxBy { it.first.toLong() * it.second.toLong() }
            }
            return pool.minBy { it.first.toLong() * it.second.toLong() }
        }
    }
}
