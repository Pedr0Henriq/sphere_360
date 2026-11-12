package com.example.sphere_360

import android.content.Context
import android.graphics.ImageFormat
import android.hardware.camera2.*
import android.media.ImageReader
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.atomic.AtomicBoolean

internal class Camera2StillProbe(
    private val context: Context
) {
    private val manager =
        context.getSystemService(Context.CAMERA_SERVICE) as CameraManager

    private val busy = AtomicBoolean(false)

    @Suppress("DEPRECATION")
    fun capture(
        cameraId: String,
        result: MethodChannel.Result
    ) {
        if (!busy.compareAndSet(false, true)) {
            result.error(
                "CAMERA_BUSY",
                "Já existe um teste de captura em andamento.",
                null
            )
            return
        }

        val thread = HandlerThread("Sphere360StillProbe")
        thread.start()

        val worker = Handler(thread.looper)
        val main = Handler(Looper.getMainLooper())

        val finished = AtomicBoolean(false)

        var camera: CameraDevice? = null
        var session: CameraCaptureSession? = null
        var reader: ImageReader? = null

        lateinit var timeout: Runnable

        fun finish(
            status: String,
            details: String? = null,
            path: String? = null,
            width: Int? = null,
            height: Int? = null
        ) {
            if (!finished.compareAndSet(false, true)) return

            main.removeCallbacks(timeout)

            worker.post {
                try {
                    session?.close()
                } catch (_: Exception) {}

                try {
                    camera?.close()
                } catch (_: Exception) {}

                try {
                    reader?.close()
                } catch (_: Exception) {}

                busy.set(false)

                main.post {
                    result.success(
                        mapOf(
                            "cameraId" to cameraId,
                            "status" to status,
                            "details" to details,
                            "path" to path,
                            "width" to width,
                            "height" to height
                        )
                    )
                }

                thread.quitSafely()
            }
        }

        timeout = Runnable {
            finish(
                status = "TIMEOUT",
                details = "Captura não concluída em 15 segundos."
            )
        }

        main.postDelayed(timeout, 15000L)

        try {
            val characteristics =
                manager.getCameraCharacteristics(cameraId)

            val streamMap = characteristics.get(
                CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP
            ) ?: error("Configurações de saída indisponíveis.")

            val size = streamMap
                .getOutputSizes(ImageFormat.JPEG)
                ?.maxByOrNull {
                    it.width.toLong() * it.height.toLong()
                }
                ?: error("A câmera não oferece saída JPEG.")

            reader = ImageReader.newInstance(
                size.width,
                size.height,
                ImageFormat.JPEG,
                2
            )

            reader!!.setOnImageAvailableListener(
                { imageReader ->
                    val image =
                        imageReader.acquireNextImage()
                            ?: return@setOnImageAvailableListener

                    try {
                        image.use {
                            if (finished.get()) {
                                return@use
                            }

                            val buffer = it.planes[0].buffer
                            val bytes = ByteArray(buffer.remaining())

                            buffer.get(bytes)

                            val file = File(
                                context.cacheDir,
                                "sphere360_ultrawide_${System.currentTimeMillis()}.jpg"
                            )

                            file.writeBytes(bytes)

                            finish(
                                status = "CAPTURED",
                                details = "JPEG registrado com sucesso.",
                                path = file.absolutePath,
                                width = it.width,
                                height = it.height
                            )
                        }
                    } catch (error: Exception) {
                        finish(
                            status = "IMAGE_ERROR",
                            details = error.message
                        )
                    }
                },
                worker
            )

            manager.openCamera(
                cameraId,

                object : CameraDevice.StateCallback() {

                    override fun onOpened(device: CameraDevice) {
                        camera = device

                        if (finished.get()) {
                            device.close()
                            return
                        }

                        try {
                            device.createCaptureSession(
                                listOf(reader!!.surface),

                                object : CameraCaptureSession.StateCallback() {

                                    override fun onConfigured(
                                        captureSession: CameraCaptureSession
                                    ) {
                                        session = captureSession

                                        try {
                                            val request =
                                                device.createCaptureRequest(
                                                    CameraDevice.TEMPLATE_STILL_CAPTURE
                                                ).apply {
                                                    addTarget(reader!!.surface)

                                                    set(
                                                        CaptureRequest.CONTROL_MODE,
                                                        CameraMetadata.CONTROL_MODE_AUTO
                                                    )

                                                    // Apenas para o teste em retrato.
                                                    set(
                                                        CaptureRequest.JPEG_ORIENTATION,
                                                        90
                                                    )
                                                }.build()

                                            captureSession.capture(
                                                request,
                                                object : CameraCaptureSession.CaptureCallback() {
                                                    override fun onCaptureFailed(
                                                        session: CameraCaptureSession,
                                                        request: CaptureRequest,
                                                        failure: CaptureFailure
                                                    ) {
                                                        finish(
                                                            status = "CAPTURE_FAILED",
                                                            details = "Reason: ${failure.reason}"
                                                        )
                                                    }
                                                },
                                                worker
                                            )

                                        } catch (error: Exception) {
                                            finish(
                                                "REQUEST_ERROR",
                                                error.message
                                            )
                                        }
                                    }

                                    override fun onConfigureFailed(
                                        captureSession: CameraCaptureSession
                                    ) {
                                        session = captureSession

                                        finish(
                                            "CONFIGURATION_FAILED",
                                            "A sessão de captura não foi configurada."
                                        )
                                    }
                                },
                                worker
                            )
                        } catch (error: Exception) {
                            finish(
                                "SESSION_ERROR",
                                error.message
                            )
                        }
                    }

                    override fun onDisconnected(
                        device: CameraDevice
                    ) {
                        camera = device

                        finish(
                            "DISCONNECTED",
                            "Câmera desconectada."
                        )
                    }

                    override fun onError(
                        device: CameraDevice,
                        error: Int
                    ) {
                        camera = device

                        finish(
                            "CAMERA_ERROR",
                            "CameraDevice error: $error"
                        )
                    }
                },
                worker
            )

        } catch (error: Exception) {
            finish(
                status = "EXCEPTION",
                details = "${error.javaClass.simpleName}: ${error.message}"
            )
        }
    }
}