package com.example.sphere_360

import com.example.sphere_360.SpherePoseRefiner.Intrinsics
import com.example.sphere_360.SpherePoseRefiner.Quaternion
import com.example.sphere_360.SpherePoseRefiner.Vec
import kotlin.math.cos
import kotlin.math.pow
import kotlin.math.sin

/** Geometry uses the 320x180 calibration plane; observations scale into it. */
internal class VideoVisualGeometry(private val k: Intrinsics, sensorOrientation: Int) {
    private val angle = Math.toRadians(-sensorOrientation.toDouble())

    fun bearing(xPixel: Double, yPixel: Double): Vec {
        val x = (xPixel - k.cx) / k.fx
        val y = (k.cy - yPixel) / k.fy
        return Vec(cos(angle) * x - sin(angle) * y,
            sin(angle) * x + cos(angle) * y, -1.0).normalized()
    }

    fun project(ray: Vec): Pair<Double, Double>? {
        if (ray.z >= -1e-6) return null
        val x = cos(angle)*ray.x + sin(angle)*ray.y
        val y = -sin(angle)*ray.x + cos(angle)*ray.y
        val u = k.cx + k.fx*x/-ray.z
        val v = k.cy - k.fy*y/-ray.z
        return if (u in 0.0..320.0 && v in 0.0..180.0) u to v else null
    }

    /** Symmetric solid-angle overlap estimate of the rotated rectangular fields. */
    fun overlap(a: Quaternion, b: Quaternion): Double {
        fun fraction(from: Quaternion, to: Quaternion): Double {
            val rotation = to.conjugate().multiply(from)
            var inside = 0.0
            var total = 0.0
            for (y in 0 until 9) for (x in 0 until 16) {
                val u0 = (x + .5) * 320 / 16
                val v0 = (y + .5) * 180 / 9
                val nx = (u0 - k.cx) / k.fx
                val ny = (v0 - k.cy) / k.fy
                val weight = (1 + nx * nx + ny * ny).pow(-1.5)
                total += weight
                val ray = rotation.rotate(bearing(u0, v0))
                val sx = cos(angle) * ray.x + sin(angle) * ray.y
                val sy = -sin(angle) * ray.x + cos(angle) * ray.y
                if (ray.z < 0) {
                    val u = k.cx + k.fx * sx / -ray.z
                    val v = k.cy - k.fy * sy / -ray.z
                    if (u in 0.0..320.0 && v in 0.0..180.0) inside += weight
                }
            }
            return inside / total
        }
        return minOf(fraction(a, b), fraction(b, a))
    }
}
