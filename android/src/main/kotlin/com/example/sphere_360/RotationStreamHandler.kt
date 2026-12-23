package com.example.sphere_360

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import io.flutter.plugin.common.EventChannel
import kotlin.math.sqrt

internal class RotationStreamHandler(
    context: Context
) : EventChannel.StreamHandler, SensorEventListener {

    private val sensorManager =
        context.getSystemService(Context.SENSOR_SERVICE) as SensorManager

    // Prioriza GAME_ROTATION_VECTOR (giroscópio + acelerômetro, sem magnetômetro)
    // para evitar saltos e distorções magnéticas em ambientes internos.
    private val rotationSensor: Sensor? =
        sensorManager.getDefaultSensor(Sensor.TYPE_GAME_ROTATION_VECTOR)
            ?: sensorManager.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR)
            ?: sensorManager.getDefaultSensor(Sensor.TYPE_GEOMAGNETIC_ROTATION_VECTOR)

    private val gyroscopeSensor =
        sensorManager.getDefaultSensor(Sensor.TYPE_GYROSCOPE)

    private var eventSink: EventChannel.EventSink? = null
    private var latestAngularVelocityDegreesPerSecond: Double? = null
    private var latestGyroscopeTimestampNanos: Long = 0

    override fun onListen(
        arguments: Any?,
        events: EventChannel.EventSink
    ) {

        sensorManager.unregisterListener(this)

        val sensor = rotationSensor

        if (sensor == null) {
            events.error(
                "SENSOR_UNAVAILABLE",
                "Sensor de orientação indisponível.",
                null
            )
            return
        }

        eventSink = events
        latestAngularVelocityDegreesPerSecond = null
        latestGyroscopeTimestampNanos = 0

        val registered = sensorManager.registerListener(
            this,
            sensor,
            SensorManager.SENSOR_DELAY_GAME
        )

        if (gyroscopeSensor != null) {
            sensorManager.registerListener(
                this,
                gyroscopeSensor,
                SensorManager.SENSOR_DELAY_GAME
            )
        }

        if (!registered) {
            eventSink = null

            events.error(
                "SENSOR_REGISTRATION_FAILED",
                "Não foi possível iniciar o sensor.",
                null
            )
        }
    }

    override fun onSensorChanged(event: SensorEvent) {
        if (event.sensor.type == Sensor.TYPE_GYROSCOPE) {
            val radiansPerSecond = sqrt(
                event.values[0] * event.values[0] +
                    event.values[1] * event.values[1] +
                    event.values[2] * event.values[2]
            )
            latestAngularVelocityDegreesPerSecond =
                Math.toDegrees(radiansPerSecond.toDouble())
            latestGyroscopeTimestampNanos = event.timestamp
            return
        }

        if (event.sensor.type != rotationSensor?.type) {
            return
        }

        val sink = eventSink ?: return

        val quaternion = FloatArray(4)

        SensorManager.getQuaternionFromVector(
            quaternion,
            event.values
        )

        val gyroIsRecent = latestGyroscopeTimestampNanos != 0L &&
            kotlin.math.abs(event.timestamp - latestGyroscopeTimestampNanos) <= 250_000_000L

        sink.success(
            mapOf(
                "w" to quaternion[0].toDouble(),
                "x" to quaternion[1].toDouble(),
                "y" to quaternion[2].toDouble(),
                "z" to quaternion[3].toDouble(),
                "timestampNanos" to event.timestamp,
                "angularVelocityDegreesPerSecond" to
                    if (gyroIsRecent) latestAngularVelocityDegreesPerSecond else null
            )
        )
    }

    override fun onAccuracyChanged(
        sensor: Sensor?,
        accuracy: Int
    ) {}

    override fun onCancel(arguments: Any?) {
        dispose()
    }

    fun dispose() {
        sensorManager.unregisterListener(this)
        eventSink = null
        latestAngularVelocityDegreesPerSecond = null
        latestGyroscopeTimestampNanos = 0
    }
}
