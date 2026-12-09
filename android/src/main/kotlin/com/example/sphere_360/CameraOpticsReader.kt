package com.example.sphere_360

import android.content.Context
import android.graphics.ImageFormat
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.os.Build
import android.graphics.Rect
import kotlin.math.atan

internal class CameraOpticsReader(context: Context) {

    private val cameraManager =
        context.getSystemService(Context.CAMERA_SERVICE) as CameraManager

    /**
     * Returns advertised and bounded additional Camera2 IDs with optical
     * metadata. The numeric range is only a compatibility fallback, never a
     * universal camera-ID rule. Opening is verified by the selected backend
     * after the user chooses a lens.
     */
    fun discoverAdditionalCameras(): List<Map<String, Any?>> {
        val advertisedIds = cameraManager.cameraIdList.toSet()
        val candidateIds = candidateIds(advertisedIds)
        val results = mutableListOf<Map<String, Any?>>()

        for (cameraId in candidateIds.sorted()) {
            try {
                val characteristics =
                    cameraManager.getCameraCharacteristics(cameraId)

                val focalLengths = characteristics.get(
                    CameraCharacteristics.LENS_INFO_AVAILABLE_FOCAL_LENGTHS
                )?.map { it.toDouble() } ?: emptyList()

                val sensorSize = characteristics.get(
                    CameraCharacteristics.SENSOR_INFO_PHYSICAL_SIZE
                )

                val focalLength = focalLengths.firstOrNull()
                val horizontalFov = if (
                    sensorSize != null && focalLength != null
                ) {
                    Math.toDegrees(
                        2.0 * atan(
                            sensorSize.width.toDouble() / (2.0 * focalLength)
                        )
                    )
                } else {
                    null
                }

                val verticalFov = if (
                    sensorSize != null && focalLength != null
                ) {
                    Math.toDegrees(
                        2.0 * atan(
                            sensorSize.height.toDouble() / (2.0 * focalLength)
                        )
                    )
                } else {
                    null
                }

                val streamMap = characteristics.get(
                    CameraCharacteristics.SCALER_STREAM_CONFIGURATION_MAP
                )

                val jpegSizes = streamMap
                    ?.getOutputSizes(ImageFormat.JPEG)
                    ?.sortedByDescending {
                        it.width.toLong() * it.height.toLong()
                    }
                    ?.take(5)
                    ?.map { "${it.width}x${it.height}" }
                    ?: emptyList()

                val maxJpegSize = streamMap
                    ?.getOutputSizes(ImageFormat.JPEG)
                    ?.maxByOrNull { it.width.toLong() * it.height.toLong() }

                val minimumFocusDistance = characteristics.get(
                    CameraCharacteristics.LENS_INFO_MINIMUM_FOCUS_DISTANCE
                )

                val capabilities = characteristics.get(
                    CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES
                )
                val logicalMultiCamera = if (Build.VERSION.SDK_INT >= 28) {
                    capabilities?.contains(
                        CameraCharacteristics
                            .REQUEST_AVAILABLE_CAPABILITIES_LOGICAL_MULTI_CAMERA
                    ) == true
                } else {
                    false
                }
                val physicalCameraIds = if (Build.VERSION.SDK_INT >= 28) {
                    characteristics.physicalCameraIds.toList()
                } else {
                    emptyList()
                }

                val facing = characteristics.get(
                    CameraCharacteristics.LENS_FACING
                )

                results.add(
                    mapOf(
                        "id" to cameraId,
                        "status" to "CHARACTERISTICS_AVAILABLE",
                        "advertised" to advertisedIds.contains(cameraId),
                        "isBackCamera" to (
                            facing == CameraCharacteristics.LENS_FACING_BACK
                        ),
                        "focalLengthsMm" to focalLengths,
                        "sensorWidthMm" to sensorSize?.width?.toDouble(),
                        "sensorHeightMm" to sensorSize?.height?.toDouble(),
                        "horizontalFov" to horizontalFov,
                        "verticalFov" to verticalFov,
                        "jpegSizes" to jpegSizes,
                        "maxJpegWidth" to maxJpegSize?.width,
                        "maxJpegHeight" to maxJpegSize?.height,
                        "minimumFocusDistance" to minimumFocusDistance,
                        "isLogicalMultiCamera" to logicalMultiCamera,
                        "physicalCameraIds" to physicalCameraIds
                    )
                )
            } catch (error: Exception) {
                results.add(
                    mapOf(
                        "id" to cameraId,
                        "status" to "UNAVAILABLE",
                        "error" to error.javaClass.simpleName
                    )
                )
            }
        }

        return results
    }

    companion object {
        fun candidateIds(advertisedIds: Set<String>, preferredId: String? = null): Set<String> =
            advertisedIds + (2..9).map(Int::toString) + listOfNotNull(preferredId)
    }

    fun read(cameraId: String): Map<String, Any?> {
        // Alguns aparelhos permitem consultar características de IDs físicos
        // que não aparecem em cameraIdList. A abertura continua sendo validada
        // pelo backend Camera2, mas a calibração não deve descartar esse ID.
        val characteristics =
            cameraManager.getCameraCharacteristics(cameraId)

        val sensorSize = characteristics.get(
            CameraCharacteristics.SENSOR_INFO_PHYSICAL_SIZE
        )

        val focalLengths = characteristics.get(
            CameraCharacteristics.LENS_INFO_AVAILABLE_FOCAL_LENGTHS
        )?.map { it.toDouble() } ?: emptyList()

        val focalLength = focalLengths.firstOrNull()
        val horizontalFov = if (
            sensorSize != null && focalLength != null
        ) {
            Math.toDegrees(
                2.0 * atan(
                    sensorSize.width.toDouble() / (2.0 * focalLength)
                )
            )
        } else {
            null
        }

        val verticalFov = if (
            sensorSize != null && focalLength != null
        ) {
            Math.toDegrees(
                2.0 * atan(
                    sensorSize.height.toDouble() / (2.0 * focalLength)
                )
            )
        } else {
            null
        }

        val sensorOrientation = characteristics.get(
            CameraCharacteristics.SENSOR_ORIENTATION
        )

        val intrinsicCalibration = characteristics.get(
            CameraCharacteristics.LENS_INTRINSIC_CALIBRATION
        )?.map { it.toDouble() } ?: emptyList()

        val distortion = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            characteristics.get(CameraCharacteristics.LENS_DISTORTION)
                ?.map { it.toDouble() }
        } else {
            null
        }

        val activeArray = characteristics.get(
            CameraCharacteristics.SENSOR_INFO_ACTIVE_ARRAY_SIZE
        )?.let(::rectToList)

        val preCorrectionArray = characteristics.get(
            CameraCharacteristics.SENSOR_INFO_PRE_CORRECTION_ACTIVE_ARRAY_SIZE
        )?.let(::rectToList)

        val lensPoseRotation = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            characteristics.get(CameraCharacteristics.LENS_POSE_ROTATION)
                ?.map { it.toDouble() }
        } else {
            null
        }

        val lensPoseTranslation = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            characteristics.get(CameraCharacteristics.LENS_POSE_TRANSLATION)
                ?.map { it.toDouble() }
        } else {
            null
        }

        val lensPoseReference = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            characteristics.get(CameraCharacteristics.LENS_POSE_REFERENCE)
        } else {
            null
        }

        val distortionModes = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            characteristics.get(
                CameraCharacteristics.DISTORTION_CORRECTION_AVAILABLE_MODES
            )?.map { it.toInt() } ?: emptyList()
        } else {
            emptyList()
        }

        val timestampSource = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            characteristics.get(CameraCharacteristics.SENSOR_INFO_TIMESTAMP_SOURCE)
        } else {
            null
        }

        val maxDigitalZoom = characteristics.get(
            CameraCharacteristics.SCALER_AVAILABLE_MAX_DIGITAL_ZOOM
        )?.toDouble()

        val capabilities = characteristics.get(
            CameraCharacteristics.REQUEST_AVAILABLE_CAPABILITIES
        )

        val isLogicalMultiCamera =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                capabilities?.contains(
                    CameraCharacteristics
                        .REQUEST_AVAILABLE_CAPABILITIES_LOGICAL_MULTI_CAMERA
                ) == true
            } else {
                false
            }

        val physicalCameraIds =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                characteristics.physicalCameraIds.toList()
            } else {
                emptyList()
            }

        return mapOf(
            "cameraId" to cameraId,
            "sensorWidthMm" to sensorSize?.width?.toDouble(),
            "sensorHeightMm" to sensorSize?.height?.toDouble(),
            "focalLengthsMm" to focalLengths,
            "estimatedHorizontalFovDeg" to horizontalFov,
            "estimatedVerticalFovDeg" to verticalFov,
            "sensorOrientationDeg" to sensorOrientation,
            "intrinsicCalibration" to intrinsicCalibration,
            "distortion" to distortion,
            "activeArray" to activeArray,
            "preCorrectionActiveArray" to preCorrectionArray,
            "lensPoseRotation" to lensPoseRotation,
            "lensPoseTranslation" to lensPoseTranslation,
            "lensPoseReference" to lensPoseReference,
            "distortionCorrectionAvailableModes" to distortionModes,
            "distortionCorrectionMode" to "unknown",
            "sensorTimestampSource" to timestampSource,
            "maxDigitalZoom" to maxDigitalZoom,
            "isLogicalMultiCamera" to isLogicalMultiCamera,
            "physicalCameraIds" to physicalCameraIds
        )
    }

    private fun rectToList(rect: Rect): List<Int> = listOf(
        rect.left,
        rect.top,
        rect.right,
        rect.bottom
    )
}
