package com.example.sphere_360

import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.MediaMuxer
import android.os.Build
import android.os.Handler
import android.os.SystemClock
import org.json.JSONObject
import java.io.File
import kotlin.math.sqrt

internal class VideoEncoder(profile: VideoCameraProfiles.Profile) : AutoCloseable {
    private val codec = MediaCodec.createByCodecName(profile.encoder)
    val surface: android.view.Surface
    private var muxer: MediaMuxer? = null
    private var track = -1
    private val info = MediaCodec.BufferInfo()
    val timestampsUs = ArrayList<Long>()

    init {
        var input: android.view.Surface? = null
        try {
            val size = profile.video
            val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, size.width, size.height)
            format.setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
            format.setInteger(MediaFormat.KEY_BIT_RATE, if (size.width >= 3840) 32_000_000 else 12_000_000)
            format.setInteger(MediaFormat.KEY_FRAME_RATE, profile.fps.upper)
            format.setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)
            format.setInteger(MediaFormat.KEY_PROFILE, MediaCodecInfo.CodecProfileLevel.AVCProfileBaseline)
            if (Build.VERSION.SDK_INT >= 29) {
                format.setInteger(MediaFormat.KEY_MAX_B_FRAMES, 0)
            }
            codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
            input = codec.createInputSurface()
            codec.start()
            surface = input
        } catch (error: Exception) {
            input?.release()
            codec.release()
            throw error
        }
    }

    fun begin(file: File) {
        muxer = MediaMuxer(file.path, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
    }

    fun drain(waitUs: Long = 0): Boolean {
        val writer = checkNotNull(muxer)
        // Bound each drain so camera and sensor callbacks cannot be starved.
        repeat(24) {
            when (val index = codec.dequeueOutputBuffer(info, waitUs)) {
                MediaCodec.INFO_TRY_AGAIN_LATER -> return false
                MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                    track = writer.addTrack(codec.outputFormat)
                    writer.start()
                }
                else -> if (index >= 0) {
                    val eos = info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                    try {
                        if (info.size > 0 && info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0) {
                            val original = info.presentationTimeUs
                            check(timestampsUs.lastOrNull()?.let { original > it } != false) {
                                "PTS do encoder fora de ordem."
                            }
                            val buffer = checkNotNull(codec.getOutputBuffer(index))
                            info.presentationTimeUs = original - (timestampsUs.firstOrNull() ?: original)
                            writer.writeSampleData(track, buffer, info)
                            timestampsUs += original
                        }
                    } finally {
                        codec.releaseOutputBuffer(index, false)
                    }
                    if (eos) return true
                }
            }
        }
        return false
    }

    fun finish() {
        codec.signalEndOfInputStream()
        val deadline = SystemClock.elapsedRealtime() + 3500
        while (!drain(10_000)) {
            check(SystemClock.elapsedRealtime() < deadline) { "O encoder não finalizou o vídeo." }
        }
        check(timestampsUs.isNotEmpty()) { "O encoder não produziu frames." }
        val writer = checkNotNull(muxer)
        try {
            writer.stop()
        } finally {
            muxer = null
            writer.release()
        }
    }

    override fun close() {
        runCatching { codec.stop() }
        runCatching { codec.release() }
        surface.release()
        muxer?.let { runCatching { it.release() } }
        muxer = null
    }
}

internal class VideoSensorLog(
    private val manager: SensorManager,
    handler: Handler,
    file: File,
) : SensorEventListener, AutoCloseable {
    private val writer = file.bufferedWriter()
    var orientations = 0
        private set
    var gyroscopeSamples = 0
        private set
    private val rotation = FloatArray(4)
    var failure: Exception? = null
        private set

    init {
        try {
            for (type in listOf(Sensor.TYPE_ROTATION_VECTOR, Sensor.TYPE_GYROSCOPE)) {
                val sensor = manager.getDefaultSensor(type)
                check(sensor != null && manager.registerListener(this, sensor, 10_000, handler)) {
                    "Sensor necessário indisponível: ${if (type == Sensor.TYPE_GYROSCOPE) "giroscópio" else "orientação"}."
                }
            }
        } catch (error: Exception) {
            manager.unregisterListener(this)
            writer.close()
            throw error
        }
    }

    override fun onSensorChanged(event: SensorEvent) {
        if (failure != null) return
        try {
            if (event.sensor.type == Sensor.TYPE_ROTATION_VECTOR) {
                SensorManager.getQuaternionFromVector(rotation, event.values)
                writer.appendLine(JSONObject().put("type", "orientation").put("timestampNanos", event.timestamp)
                    .put("w", rotation[0]).put("x", rotation[1]).put("y", rotation[2]).put("z", rotation[3])
                    .put("accuracy", event.accuracy).toString())
                orientations++
            } else {
                val (x, y, z) = event.values
                writer.appendLine(JSONObject().put("type", "gyroscope").put("timestampNanos", event.timestamp)
                    .put("x", x).put("y", y).put("z", z)
                    .put("angularVelocityDegreesPerSecond", Math.toDegrees(sqrt((x*x + y*y + z*z).toDouble()))).toString())
                gyroscopeSamples++
            }
        } catch (error: Exception) {
            failure = error
        }
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) = Unit

    override fun close() {
        manager.unregisterListener(this)
        writer.close()
    }
}

/** Only compare clock domains explicitly requested on the encoder surface. */
internal object VideoTimestampMatch {
    fun find(exposuresNanos: List<Long>, encoderPtsUs: Long): Int? {
        val timestamp = encoderPtsUs * 1000
        val index = exposuresNanos.binarySearch(timestamp)
        if (index >= 0) return index
        val next = -index - 1
        val matches = (next - 1..next).filter {
            it in exposuresNanos.indices && kotlin.math.abs(exposuresNanos[it] - timestamp) < 1000
        }
        return matches.singleOrNull()
    }
}
