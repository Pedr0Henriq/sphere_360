package com.example.sphere_360

import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.mockito.Mockito
import kotlin.test.Test
import kotlin.test.assertEquals

/*
 * This demonstrates a simple unit test of the Kotlin portion of this plugin's implementation.
 *
 * Once you have built the plugin's example app, you can run these tests from the command
 * line by running `./gradlew testDebugUnitTest` in the `example/android/` directory, or
 * you can run them directly from IDEs that support JUnit such as Android Studio.
 */

internal class Sphere360PluginTest {
    @Test
    fun onMethodCall_getPlatformVersion_returnsExpectedValue() {
        val plugin = Sphere360Plugin()

        val call = MethodCall("getPlatformVersion", null)
        val mockResult: MethodChannel.Result = Mockito.mock(MethodChannel.Result::class.java)
        plugin.onMethodCall(call, mockResult)

        Mockito.verify(mockResult).success("Android " + android.os.Build.VERSION.RELEASE)
    }

    @Test
    fun selectPanoramaJpegSize_capsLongEdgeWhilePreservingNativeAspectRatio() {
        val sizes = listOf(
            4032 to 3024, // 4:3 12MP (native)
            3264 to 2448, // 4:3 ~8MP (ideal cap)
            3264 to 1836, // 16:9 (different aspect)
            2560 to 1920, // 4:3 ~5MP
            1920 to 1080, // 16:9
        )
        assertEquals(3264 to 2448, Camera2Controller.selectPanoramaJpegSize(sizes))
    }

    @Test
    fun selectPanoramaJpegSize_fallsBackToSmallestNativeAspectAboveCap() {
        val sizes = listOf(
            8000 to 6000,
            4000 to 3000,
            3200 to 1800, // 16:9 (ignored because native is 4:3)
        )
        assertEquals(4000 to 3000, Camera2Controller.selectPanoramaJpegSize(sizes))
    }
}
