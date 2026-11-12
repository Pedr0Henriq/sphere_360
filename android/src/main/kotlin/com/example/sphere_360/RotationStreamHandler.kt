package com.example.sphere_360

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import io.flutter.plugin.common.EventChannel

internal class RotationStreamHandler(
    context: Context
) : EventChannel.StreamHandler, SensorEventListener {

    private val sensorManager =
        context.getSystemService(Context.SENSOR_SERVICE) as SensorManager

    private val rotationSensor =
        sensorManager.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR)

    private var eventSink: EventChannel.EventSink? = null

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

        val registered = sensorManager.registerListener(
            this,
            sensor,
            SensorManager.SENSOR_DELAY_GAME
        )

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
        if (event.sensor.type != Sensor.TYPE_ROTATION_VECTOR) {
            return
        }

        val sink = eventSink ?: return

        val quaternion = FloatArray(4)

        SensorManager.getQuaternionFromVector(
            quaternion,
            event.values
        )

        sink.success(
            mapOf(
                "w" to quaternion[0].toDouble(),
                "x" to quaternion[1].toDouble(),
                "y" to quaternion[2].toDouble(),
                "z" to quaternion[3].toDouble(),
                "timestampNanos" to event.timestamp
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
    }
}
