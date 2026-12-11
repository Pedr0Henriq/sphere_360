package com.example.sphere_360

import com.example.sphere_360.SpherePoseRefiner.Quaternion
import com.example.sphere_360.SpherePoseRefiner.Vec
import kotlin.math.abs
import kotlin.math.acos
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.sin

/** Video-only calibrated RANSAC. A converged symmetric eigensolve replaces
 * fixed power iterations, which are unreliable on narrow bearing clusters.
 * Consensus is always recomputed after refitting; stale inliers are not edges. */
internal object VideoRotationEstimator {
    fun estimate(from: List<Vec>, to: List<Vec>, seed: Int): SpherePoseRefiner.Estimate? {
        if (from.size != to.size || from.size < 16) return null
        val random = java.util.Random(seed.toLong())
        fun consensus(q: Quaternion) = from.indices.filter {
            acos(q.rotate(from[it]).dot(to[it]).coerceIn(-1.0, 1.0)) <= Math.toRadians(2.0)
        }
        var best = emptyList<Int>()
        repeat(72) {
            val ids = IntArray(3) { random.nextInt(from.size) }.toSet()
            if (ids.size == 3) {
                val q = fit(ids.map(from::get), ids.map(to::get))
                val inliers = consensus(q)
                if (inliers.size > best.size) best = inliers
            }
        }
        if (best.size < 12) return null
        var q = fit(best.map(from::get), best.map(to::get))
        repeat(2) {
            best = consensus(q)
            if (best.size < 12) return null
            q = fit(best.map(from::get), best.map(to::get))
        }
        val final = consensus(q)
        return if (final.size >= 12) SpherePoseRefiner.Estimate(q, final) else null
    }

    internal fun fit(from: List<Vec>, to: List<Vec>): Quaternion {
        require(from.size == to.size && from.size >= 3)
        val s = Array(3) { DoubleArray(3) }
        for (i in from.indices) {
            val a = from[i]; val b = to[i]
            val av = doubleArrayOf(a.x,a.y,a.z); val bv = doubleArrayOf(b.x,b.y,b.z)
            for (r in 0..2) for (c in 0..2) s[r][c] += av[r]*bv[c]
        }
        val tr = s[0][0]+s[1][1]+s[2][2]
        val n = arrayOf(
            doubleArrayOf(tr,s[1][2]-s[2][1],s[2][0]-s[0][2],s[0][1]-s[1][0]),
            doubleArrayOf(s[1][2]-s[2][1],s[0][0]-s[1][1]-s[2][2],s[0][1]+s[1][0],s[0][2]+s[2][0]),
            doubleArrayOf(s[2][0]-s[0][2],s[0][1]+s[1][0],-s[0][0]+s[1][1]-s[2][2],s[1][2]+s[2][1]),
            doubleArrayOf(s[0][1]-s[1][0],s[0][2]+s[2][0],s[1][2]+s[2][1],-s[0][0]-s[1][1]+s[2][2]))
        val vectors = Array(4) { r -> DoubleArray(4) { c -> if (r==c) 1.0 else 0.0 } }
        // Jacobi rotations preserve symmetry and accumulate orthonormal eigenvectors.
        for (iteration in 0 until 80) {
            var p=0; var q=1
            for (r in 0..3) for (c in r+1..3) if (abs(n[r][c]) > abs(n[p][q])) { p=r; q=c }
            if (abs(n[p][q]) < 1e-12 * from.size) break
            val theta=.5*atan2(2*n[p][q], n[q][q]-n[p][p])
            val c=cos(theta); val t=sin(theta)
            val pp=n[p][p]; val qq=n[q][q]; val pq=n[p][q]
            for (i in 0..3) if (i!=p && i!=q) {
                val ip=n[i][p]; val iq=n[i][q]
                n[i][p]=c*ip-t*iq; n[p][i]=n[i][p]
                n[i][q]=t*ip+c*iq; n[q][i]=n[i][q]
            }
            n[p][p]=c*c*pp-2*c*t*pq+t*t*qq
            n[q][q]=t*t*pp+2*c*t*pq+c*c*qq
            n[p][q]=0.0; n[q][p]=0.0
            for (i in 0..3) {
                val ip=vectors[i][p]; val iq=vectors[i][q]
                vectors[i][p]=c*ip-t*iq; vectors[i][q]=t*ip+c*iq
            }
        }
        val best=(0..3).maxBy { n[it][it] }
        return Quaternion(vectors[0][best],vectors[1][best],vectors[2][best],vectors[3][best]).normalized()
    }
}
