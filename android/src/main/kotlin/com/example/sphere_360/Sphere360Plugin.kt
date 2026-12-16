package com.example.sphere_360

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import java.io.ByteArrayOutputStream
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.PluginRegistry

class Sphere360Plugin :
    FlutterPlugin,
    MethodChannel.MethodCallHandler,
    ActivityAware,
    PluginRegistry.RequestPermissionsResultListener {

    private lateinit var methodChannel: MethodChannel

    private lateinit var orientationChannel: EventChannel

    private lateinit var rotationHandler: RotationStreamHandler

    private lateinit var cameraOpticsReader: CameraOpticsReader

    private lateinit var camera2Controller: Camera2Controller

    private lateinit var panoramaGenerator: SpherePanoramaGenerator

    private lateinit var captureVisualValidation: CaptureVisualValidation

    private lateinit var appContext: Context
    private var activity: Activity? = null
    private var cameraPermissionResult: MethodChannel.Result? = null
    private val cameraPermissionRequestCode = 3601

    override fun onAttachedToEngine(
        binding: FlutterPlugin.FlutterPluginBinding
    ) {
        appContext = binding.applicationContext
        camera2Controller = Camera2Controller(
            binding.applicationContext,
            binding.textureRegistry
        )

        panoramaGenerator = SpherePanoramaGenerator()

        captureVisualValidation = CaptureVisualValidation()

        // Comunicação de chamadas pontuais.
        methodChannel = MethodChannel(
            binding.binaryMessenger,
            "sphere_360"
        )

        methodChannel.setMethodCallHandler(this)

        // Serviço nativo de orientação.
        rotationHandler = RotationStreamHandler(
            binding.applicationContext
        )

        // Comunicação contínua com os sensores.
        orientationChannel = EventChannel(
            binding.binaryMessenger,
            "sphere_360/orientation"
        )

        orientationChannel.setStreamHandler(rotationHandler)

        cameraOpticsReader = CameraOpticsReader(
            binding.applicationContext
        )

    }

    override fun onMethodCall(
        call: MethodCall,
        result: MethodChannel.Result
    ) {
        when (call.method) {

            "requestCameraPermission" -> requestCameraPermission(result)

            "getPlatformVersion" -> {
                result.success(
                    "Android ${android.os.Build.VERSION.RELEASE}"
                )
            }

            "getCameraOptics" -> {
                val cameraId = call.argument<String>("cameraId")

                if (cameraId.isNullOrBlank()) {
                    result.error(
                        "INVALID_CAMERA",
                        "ID da câmera não informado.",
                        null
                    )
                    return
                }

                try {
                    val optics = cameraOpticsReader.read(cameraId)

                    result.success(optics)
                } catch (error: Exception) {
                    result.error(
                        "CAMERA_OPTICS_ERROR",
                        error.message,
                        null
                    )
                }
            }

            "listAdditionalCameras" -> {
                try {
                    result.success(cameraOpticsReader.discoverAdditionalCameras())
                } catch (error: Exception) {
                    result.error(
                        "CAMERA_DISCOVERY_ERROR",
                        error.message,
                        null
                    )
                }
            }

            "startCamera2" -> {
                val cameraId = call.argument<String>("cameraId")

                if (cameraId.isNullOrBlank()) {
                    result.error(
                        "INVALID_CAMERA",
                        "ID da câmera não informado.",
                        null
                    )
                    return
                }

                camera2Controller.start(cameraId, result)
            }

            "captureCamera2" -> {
                camera2Controller.capture(result)
            }

            "stopCamera2" -> {
                camera2Controller.stop(result)
            }

            "generatePanorama" -> {
                val sessionDirectory = call.argument<String>("sessionDirectory")
                val strategy = call.argument<String>("strategy")
                val poseRefinement = call.argument<String>("poseRefinement")
                if (sessionDirectory.isNullOrBlank()) {
                    result.error(
                        "INVALID_SESSION_DIRECTORY",
                        "Diretório da sessão não informado.",
                        null
                    )
                    return
                }
                panoramaGenerator.generate(sessionDirectory, strategy, poseRefinement, result)
            }

            "validateCaptureOverlap" -> {
                captureVisualValidation.validate(call, result)
            }

            "resizeJpeg" -> {
                val sourcePath = call.argument<String>("sourcePath")
                val targetWidth = call.argument<Int>("width")
                val targetHeight = call.argument<Int>("height")
                val quality = (call.argument<Int>("quality") ?: 94).coerceIn(50, 100)
                if (sourcePath.isNullOrBlank() || targetWidth == null || targetHeight == null ||
                    targetWidth <= 0 || targetHeight <= 0
                ) {
                    result.error(
                        "INVALID_RESIZE_ARGS",
                        "Parâmetros inválidos para redimensionamento JPEG.",
                        null,
                    )
                    return
                }
                Thread {
                    try {
                        val decoded = BitmapFactory.decodeFile(sourcePath)
                            ?: throw IllegalArgumentException("Não foi possível decodificar $sourcePath.")
                        val scaled = if (decoded.width == targetWidth && decoded.height == targetHeight) {
                            decoded
                        } else {
                            Bitmap.createScaledBitmap(decoded, targetWidth, targetHeight, true)
                        }
                        val out = ByteArrayOutputStream()
                        try {
                            scaled.compress(Bitmap.CompressFormat.JPEG, quality, out)
                        } finally {
                            if (scaled !== decoded) scaled.recycle()
                            decoded.recycle()
                        }
                        val bytes = out.toByteArray()
                        android.os.Handler(android.os.Looper.getMainLooper()).post {
                            result.success(bytes)
                        }
                    } catch (error: Exception) {
                        android.os.Handler(android.os.Looper.getMainLooper()).post {
                            result.error("RESIZE_JPEG_ERROR", error.message, null)
                        }
                    }
                }.start()
            }

            else -> {
                result.notImplemented()
            }
        }
    }

    private fun requestCameraPermission(result: MethodChannel.Result) {
        if (appContext.checkSelfPermission(Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED) {
            result.success(true)
            return
        }

        val currentActivity = activity
        if (currentActivity == null) {
            result.error(
                "ACTIVITY_UNAVAILABLE",
                "Não foi possível solicitar a permissão da câmera agora.",
                null,
            )
            return
        }
        if (cameraPermissionResult != null) {
            result.error(
                "PERMISSION_REQUEST_IN_PROGRESS",
                "Já existe uma solicitação de permissão em andamento.",
                null,
            )
            return
        }

        cameraPermissionResult = result
        currentActivity.requestPermissions(
            arrayOf(Manifest.permission.CAMERA),
            cameraPermissionRequestCode,
        )
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ): Boolean {
        if (requestCode != cameraPermissionRequestCode) return false
        val granted = grantResults.isNotEmpty() &&
            grantResults[0] == PackageManager.PERMISSION_GRANTED
        cameraPermissionResult?.success(granted)
        cameraPermissionResult = null
        return true
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
        binding.addRequestPermissionsResultListener(this)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        activity = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        onAttachedToActivity(binding)
    }

    override fun onDetachedFromActivity() {
        activity = null
        cameraPermissionResult?.error(
            "ACTIVITY_DETACHED",
            "A tela foi fechada antes da resposta da permissão.",
            null,
        )
        cameraPermissionResult = null
    }

    override fun onDetachedFromEngine(
        binding: FlutterPlugin.FlutterPluginBinding
    ) {
        orientationChannel.setStreamHandler(null)

        rotationHandler.dispose()

        camera2Controller.dispose()

        panoramaGenerator.dispose()

        captureVisualValidation.dispose()

        methodChannel.setMethodCallHandler(null)
        cameraPermissionResult?.error(
            "ENGINE_DETACHED",
            "O plugin foi encerrado antes da resposta da permissão.",
            null,
        )
        cameraPermissionResult = null
        activity = null

    }
}
