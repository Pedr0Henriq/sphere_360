package com.example.sphere_360

import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

internal class SpherePanoramaGenerator {
    private val executor: ExecutorService = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    fun generate(
        sessionDirectoryPath: String,
        strategyId: String?,
        poseRefinementId: String?,
        result: MethodChannel.Result,
    ) {
        executor.execute {
            val sessionDirectory = File(sessionDirectoryPath)
            val generatedNames = listOf(
                "panorama.jpg",
                "composition_report.json",
            )
            val backups = generatedNames.mapNotNull { name ->
                val original = File(sessionDirectory, name)
                if (!original.isFile) return@mapNotNull null
                val backup = File(sessionDirectory, ".${name}.previous")
                original.copyTo(backup, overwrite = true)
                original to backup
            }
            try {
                val generated = SphereReferencePanoramaGenerator().generate(
                    sessionDirectory = sessionDirectory,
                    requested = strategyId ?: "MULTIBAND_4K",
                    refinementMode = SpherePoseRefinementMode.parse(poseRefinementId),
                )
                backups.forEach { (_, backup) -> backup.delete() }
                mainHandler.post { result.success(generated) }
            } catch (error: Throwable) {
                // Uma regeneração que falhe não deixa uma panorâmica parcial
                // no lugar da versão anterior.
                generatedNames.forEach { name -> File(sessionDirectory, name).delete() }
                backups.forEach { (original, backup) ->
                    if (backup.isFile) backup.copyTo(original, overwrite = true)
                    backup.delete()
                }
                mainHandler.post {
                    result.error(
                        "PANORAMA_GENERATION_ERROR",
                        error.message ?: error.javaClass.simpleName,
                        null,
                    )
                }
            }
        }
    }

    fun dispose() {
        executor.shutdownNow()
    }
}
