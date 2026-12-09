package com.example.sphere_360

import android.graphics.Rect
import android.hardware.camera2.CameraCharacteristics as Characteristics
import android.hardware.camera2.CameraManager
import android.hardware.camera2.CameraMetadata
import android.hardware.camera2.CaptureResult
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.media.MediaFormat
import android.os.Build
import android.util.Range
import android.util.Size
import kotlin.math.atan

internal class VideoCameraProfiles(private val manager: CameraManager) {
    data class Profile(
        val id: String,
        val camera: Characteristics,
        val video: Size,
        val preview: Size,
        val fps: Range<Int>,
        val encoder: String,
        val fieldOfView: Map<String, Any?>,
    ) {
        fun description() = mapOf(
            "cameraId" to id, "width" to video.width, "height" to video.height,
            "fpsRange" to listOf(fps.lower, fps.upper), "encoder" to encoder,
            "previewWidth" to preview.width, "previewHeight" to preview.height,
            "sensorOrientation" to camera[Characteristics.SENSOR_ORIENTATION],
            "timestampSource" to camera[Characteristics.SENSOR_INFO_TIMESTAMP_SOURCE],
            "fieldOfView" to fieldOfView,
        )
    }

    data class Inventory(val cameras: List<Map<String, Any?>>, val profiles: List<Profile>)

    fun inspect(preferredId: String?): Inventory {
        val cameras = mutableListOf<Map<String, Any?>>()
        val profiles = mutableListOf<Profile>()
        val encoders = MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos.filter {
            it.isEncoder && it.supportedTypes.any { mime -> mime.equals(MediaFormat.MIMETYPE_VIDEO_AVC, true) }
        }
        val advertised = manager.cameraIdList.toSet()
        for (id in CameraOpticsReader.candidateIds(advertised, preferredId)) {
            val camera = try {
                manager.getCameraCharacteristics(id)
            } catch (_: IllegalArgumentException) {
                continue
            } catch (_: android.hardware.camera2.CameraAccessException) {
                continue
            } catch (_: SecurityException) {
                continue
            }
            if (camera[Characteristics.LENS_FACING] != Characteristics.LENS_FACING_BACK) continue
            val streams = camera[Characteristics.SCALER_STREAM_CONFIGURATION_MAP] ?: continue
            val sizes = streams.getOutputSizes(MediaCodec::class.java).orEmpty()
            val ae = camera[Characteristics.CONTROL_AE_AVAILABLE_TARGET_FPS_RANGES].orEmpty()
            val previewSizes = streams.getOutputSizes(android.graphics.SurfaceTexture::class.java).orEmpty()
            val sizeReports = sizes.map { size ->
                val duration = streams.getOutputMinFrameDuration(MediaCodec::class.java, size)
                val highSpeed = if (size in streams.highSpeedVideoSizes) {
                    streams.getHighSpeedVideoFpsRangesFor(size).map { listOf(it.lower, it.upper) }
                } else emptyList()
                mapOf("width" to size.width, "height" to size.height,
                    "minimumFrameDurationNanos" to duration.takeIf { it > 0 },
                    "highSpeedFpsRanges" to highSpeed)
            }
            cameras += mapOf(
                "cameraId" to id,
                "advertisedByCameraManager" to (id in advertised),
                "hardwareLevel" to camera[Characteristics.INFO_SUPPORTED_HARDWARE_LEVEL],
                "timestampSource" to camera[Characteristics.SENSOR_INFO_TIMESTAMP_SOURCE],
                "sensorOrientation" to camera[Characteristics.SENSOR_ORIENTATION],
                "physicalCameraIds" to if (Build.VERSION.SDK_INT >= 28) camera.physicalCameraIds.toList() else emptyList<String>(),
                "videoSizes" to sizeReports,
                "aeFpsRanges" to ae.map { listOf(it.lower, it.upper) },
                "aeLockAvailable" to camera[Characteristics.CONTROL_AE_LOCK_AVAILABLE],
                "awbLockAvailable" to camera[Characteristics.CONTROL_AWB_LOCK_AVAILABLE],
                "afModes" to camera[Characteristics.CONTROL_AF_AVAILABLE_MODES]?.toList(),
                "minimumFocusDistance" to camera[Characteristics.LENS_INFO_MINIMUM_FOCUS_DISTANCE],
                "electronicStabilizationModes" to camera[Characteristics.CONTROL_AVAILABLE_VIDEO_STABILIZATION_MODES]?.toList(),
                "opticalStabilizationModes" to camera[Characteristics.LENS_INFO_AVAILABLE_OPTICAL_STABILIZATION]?.toList(),
                "rawCalibration" to calibration(camera, sizes.firstOrNull() ?: Size(1920, 1080), null),
            )
            for (size in sizes) {
                if (size.width !in 1280..4096 || size.height !in 720..2448 ||
                    size.width * size.height > 4096 * 2160) continue
                val preview = previewSizes.filter {
                    it.width <= 1920 && it.height <= 1080 &&
                        it.width * size.height == size.width * it.height
                }.maxByOrNull { it.width * it.height } ?: continue
                val duration = maxOf(
                    streams.getOutputMinFrameDuration(MediaCodec::class.java, size),
                    streams.getOutputMinFrameDuration(android.graphics.SurfaceTexture::class.java, preview),
                )
                val geometry = calibration(camera, size, null)
                for (rate in listOf(30, 25, 24)) {
                    if (duration > 0 && duration * rate > 1_005_000_000L) continue
                    val range = ae.filter { it.upper == rate }.maxByOrNull { it.lower } ?: continue
                    val codec = encoders.firstOrNull {
                        val caps = it.getCapabilitiesForType(MediaFormat.MIMETYPE_VIDEO_AVC)
                        MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface in caps.colorFormats &&
                            caps.videoCapabilities?.areSizeAndRateSupported(size.width, size.height, rate.toDouble()) == true
                    } ?: continue
                    profiles += Profile(id, camera, size, preview, range, codec.name, geometry)
                    break
                }
            }
        }
        val ordered = profiles.sortedWith(
            compareByDescending<Profile> { it.id == preferredId }
                .thenByDescending { (it.fieldOfView["horizontalFov"] as? Double ?: 0.0) >= 82.0 }
                .thenByDescending { it.fps.upper == 30 }
                .thenByDescending { it.video.height == 2160 && it.video.width >= 3840 }
                .thenByDescending { it.video.width * it.video.height }
                .thenByDescending { it.id in advertised }
                .thenByDescending { it.fps.lower }
                .thenBy { it.id },
        )
        return Inventory(cameras, ordered)
    }

    companion object {
        fun calibration(camera: Characteristics, size: Size, result: CaptureResult?): Map<String, Any?> {
            val active = camera[Characteristics.SENSOR_INFO_ACTIVE_ARRAY_SIZE]
            val pre = camera[Characteristics.SENSOR_INFO_PRE_CORRECTION_ACTIVE_ARRAY_SIZE]
            val distortionMode = if (Build.VERSION.SDK_INT >= 28) result?.get(CaptureResult.DISTORTION_CORRECTION_MODE) else null
            val coordinateArray = if (distortionMode == CameraMetadata.DISTORTION_CORRECTION_MODE_OFF) pre ?: active else active
            val crop = result?.get(CaptureResult.SCALER_CROP_REGION) ?: coordinateArray
            val physical = camera[Characteristics.SENSOR_INFO_PHYSICAL_SIZE]
            val pixelArray = camera[Characteristics.SENSOR_INFO_PIXEL_ARRAY_SIZE]
            val focal = result?.get(CaptureResult.LENS_FOCAL_LENGTH)
                ?: camera[Characteristics.LENS_INFO_AVAILABLE_FOCAL_LENGTHS]?.firstOrNull()
            val intrinsic = if (Build.VERSION.SDK_INT >= 28) {
                result?.get(CaptureResult.LENS_INTRINSIC_CALIBRATION) ?: camera[Characteristics.LENS_INTRINSIC_CALIBRATION]
            } else camera[Characteristics.LENS_INTRINSIC_CALIBRATION]
            val distortion = if (Build.VERSION.SDK_INT >= 28) {
                result?.get(CaptureResult.LENS_DISTORTION) ?: camera[Characteristics.LENS_DISTORTION]
            } else null
            val data = mutableMapOf<String, Any?>(
                "source" to if (result == null) "static_camera2_estimate" else "capture_result_crop_model",
                "fovOpticallyMeasured" to false,
                "activeArray" to rect(active), "preCorrectionArray" to rect(pre),
                "cropRegion" to rect(crop), "distortionMode" to distortionMode,
                "rawIntrinsics" to intrinsic?.filter { it.isFinite() },
                "lensDistortion" to distortion?.filter { it.isFinite() },
                "focalLengthMm" to focal,
                "pixelArray" to pixelArray?.let { listOf(it.width, it.height) },
                "sensorPhysicalSizeMm" to physical?.let { listOf(it.width, it.height) },
            )
            if (crop == null || crop.isEmpty) return data
            val ratio = size.width.toDouble() / size.height
            val width = minOf(crop.width().toDouble(), crop.height() * ratio)
            val height = width / ratio
            val left = crop.exactCenterX() - width / 2
            val top = crop.exactCenterY() - height / 2
            val rawCenterX = if (intrinsic != null && intrinsic.size >= 5 && pre != null) {
                intrinsic[2] + pre.left - left
            } else Double.NaN
            val rawCenterY = if (intrinsic != null && intrinsic.size >= 5 && pre != null) {
                intrinsic[3] + pre.top - top
            } else Double.NaN
            val fx: Double
            val fy: Double
            val centerX: Double
            val centerY: Double
            if (intrinsic != null && rawCenterX in 1.0..(width - 1.0) &&
                rawCenterY in 1.0..(height - 1.0) &&
                intrinsic.all { it.isFinite() } && intrinsic[0] > 0 && intrinsic[1] > 0) {
                fx = intrinsic[0].toDouble()
                fy = intrinsic[1].toDouble()
                centerX = rawCenterX
                centerY = rawCenterY
                data["intrinsicsSource"] = "camera2_pre_correction_model"
            } else if (focal != null && focal > 0 && physical != null && pixelArray != null) {
                fx = focal.toDouble() * pixelArray.width / physical.width
                fy = focal.toDouble() * pixelArray.height / physical.height
                centerX = (coordinateArray?.exactCenterX()?.toDouble() ?: crop.exactCenterX().toDouble()) - left
                centerY = (coordinateArray?.exactCenterY()?.toDouble() ?: crop.exactCenterY().toDouble()) - top
                data["intrinsicsSource"] = "physical_focal_length_estimate"
            } else return data
            if (centerX !in 0.0..width || centerY !in 0.0..height) return data
            data["videoCrop"] = listOf(left, top, width, height)
            data["videoIntrinsics"] = listOf(fx * size.width / width, fy * size.height / height,
                centerX * size.width / width, centerY * size.height / height)
            data["horizontalFov"] = Math.toDegrees(2 * atan(minOf(centerX, width - centerX) / fx))
            data["verticalFov"] = Math.toDegrees(2 * atan(minOf(centerY, height - centerY) / fy))
            return data
        }

        fun rect(rect: Rect?) = rect?.let { listOf(it.left, it.top, it.right, it.bottom) }
    }
}
