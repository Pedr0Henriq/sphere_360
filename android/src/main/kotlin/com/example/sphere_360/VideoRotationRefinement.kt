package com.example.sphere_360

import com.example.sphere_360.SpherePoseRefiner.Quaternion
import com.example.sphere_360.SpherePoseRefiner.RelativeConstraint

/** Sensor priors participate in each update, before the next temporal edge can
 * propagate it. Applying priors only after sweeping a long chain lets small
 * relative biases accumulate into large absolute rotations within a sweep. */
internal object VideoRotationRefinement {
    fun optimize(original: List<Quaternion>, edges: List<RelativeConstraint>,
                 sensorConfidence: List<Double> = List(original.size) { 1.0 }): List<Quaternion> {
        require(sensorConfidence.size == original.size && sensorConfidence.all { it in 0.0..1.0 })
        if (original.isEmpty()) return emptyList()
        val q = original.toMutableList()
        fun update(index: Int, target: Quaternion, alpha: Double) {
            if (index == 0) return
            val proposal = Quaternion.slerp(q[index], target, alpha)
            q[index] = Quaternion.slerp(proposal, original[index], .07 * sensorConfidence[index]).normalized()
        }
        repeat(28) {
            edges.forEach { edge ->
                val alpha = (edge.weight / (edge.weight + 12.0)).coerceIn(.15, .75)
                update(edge.to, q[edge.from].multiply(edge.rotation.conjugate()), alpha)
                update(edge.from, q[edge.to].multiply(edge.rotation), alpha)
            }
            q[0] = original[0]
        }
        return q
    }
}
