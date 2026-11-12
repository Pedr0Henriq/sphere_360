package com.example.sphere_360

import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.EventChannel

class Sphere360Plugin :
    FlutterPlugin,
    MethodChannel.MethodCallHandler {

    private lateinit var methodChannel: MethodChannel

    private lateinit var orientationChannel: EventChannel

    private lateinit var rotationHandler: RotationStreamHandler

    private lateinit var cameraOpticsReader: CameraOpticsReader

    private lateinit var camera2StillProbe: Camera2StillProbe

    private lateinit var camera2Controller: Camera2Controller

    override fun onAttachedToEngine(
        binding: FlutterPlugin.FlutterPluginBinding
    ) {
        camera2StillProbe = Camera2StillProbe(
            binding.applicationContext
        )

        camera2Controller = Camera2Controller(
            binding.applicationContext,
            binding.textureRegistry
        )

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

            // Mantido enquanto a captura Camera2 da ultrawide não foi
            // integrada ao fluxo guiado principal.
            "captureUltraWideProbe" -> {
                val cameraId = call.argument<String>("cameraId")

                if (cameraId.isNullOrBlank()) {
                    result.error(
                        "INVALID_CAMERA",
                        "ID da câmera não informado.",
                        null
                    )
                    return
                }

                camera2StillProbe.capture(
                    cameraId,
                    result
                )
            }
            else -> {
                result.notImplemented()
            }
        }
    }

    override fun onDetachedFromEngine(
        binding: FlutterPlugin.FlutterPluginBinding
    ) {
        orientationChannel.setStreamHandler(null)

        rotationHandler.dispose()

        camera2Controller.dispose()

        methodChannel.setMethodCallHandler(null)

    }
}
