package com.example.sphere_360

import android.graphics.Color
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.ln

internal object VideoPhotometry {
    private data class Overlap(val a: Int, val b: Int, val ratios: DoubleArray)
    data class Result(val gains: List<DoubleArray>, val overlaps: Int, val before: Double?, val after: Double?)

    fun balance(frames: List<SphereReferencePanoramaGenerator.LowProjection>): Result {
        val edges = ArrayList<Overlap>()
        for (i in frames.indices) for (j in i + 1 until frames.size) {
            val a = frames[i]
            val b = frames[j]
            val samples = List(3) { ArrayList<Double>() }
            for (p in a.pixels.indices step 13) {
                if (!a.valid[p] || !b.valid[p] || a.score[p] < .25 || b.score[p] < .25) continue
                val first = a.pixels[p]
                val second = b.pixels[p]
                val ar = Color.red(first); val ag = Color.green(first); val ab = Color.blue(first)
                val br = Color.red(second); val bg = Color.green(second); val bb = Color.blue(second)
                if (minOf(ar, ag, ab, br, bg, bb) < 18 || maxOf(ar, ag, ab, br, bg, bb) > 235) continue
                val dr = ln(ar.toDouble() / br); val dg = ln(ag.toDouble() / bg); val db = ln(ab.toDouble() / bb)
                // Strong chromatic changes and large ratios often indicate motion or misregistration.
                if (maxOf(dr, dg, db) - minOf(dr, dg, db) > .26 || abs(dg) > .55) continue
                samples[0] += dr; samples[1] += dg; samples[2] += db
            }
            if (samples[0].size < 20) continue
            val medians = DoubleArray(3) { channel ->
                val values = samples[channel]
                values.sort()
                values[values.size / 2]
            }
            if (samples[1].count { abs(it - medians[1]) <= .09 } < samples[1].size * .55) continue
            edges += Overlap(i, j, medians)
        }
        val logGains = List(frames.size) { DoubleArray(3) }
        repeat(24) {
            val totals = List(frames.size) { DoubleArray(3) }
            val weights = DoubleArray(frames.size) { 1.25 }
            for (edge in edges) {
                val residual = abs(edge.ratios[1] + logGains[edge.a][1] - logGains[edge.b][1])
                val weight = if (residual <= .10) 1.0 else .10 / residual
                weights[edge.a] += weight
                weights[edge.b] += weight
                for (c in 0..2) {
                    totals[edge.a][c] += weight * (logGains[edge.b][c] - edge.ratios[c])
                    totals[edge.b][c] += weight * (logGains[edge.a][c] + edge.ratios[c])
                }
            }
            for (i in frames.indices) for (c in 0..2) {
                logGains[i][c] = .4 * logGains[i][c] + .6 * (totals[i][c] / weights[i])
            }
        }
        val gains = logGains.map { gain -> DoubleArray(3) { exp(gain[it]).coerceIn(.78, 1.28) } }
        fun metric(corrected: Boolean): Double? = edges.takeIf { it.isNotEmpty() }?.map { edge ->
            (0..2).map { channel ->
                val shift = if (corrected) ln(gains[edge.a][channel] / gains[edge.b][channel]) else 0.0
                abs(edge.ratios[channel] + shift)
            }.average()
        }?.average()
        return Result(gains, edges.size, metric(false), metric(true))
    }

    fun apply(color: Int, gain: DoubleArray): Int = Color.rgb(
        (Color.red(color) * gain[0]).toInt().coerceIn(0, 255),
        (Color.green(color) * gain[1]).toInt().coerceIn(0, 255),
        (Color.blue(color) * gain[2]).toInt().coerceIn(0, 255),
    )
}
