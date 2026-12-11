package org.github.krkr2.aether.flutter.preview

import android.content.Context
import android.util.Log
import android.view.Surface

internal object NativeRuntime {
    const val PLAYING = 2
    const val FAILED = 3
    const val FINISHED = 4

    private val loaded: Boolean by lazy {
        try {
            // Load explicitly so its existing JNI_OnLoad records the JavaVM.
            System.loadLibrary("engine_api")
            System.loadLibrary("aether_flutter_android")
            true
        } catch (error: LinkageError) {
            Log.e("AetherRuntime", "Could not load the Android runtime host", error)
            false
        }
    }

    fun install(context: Context): Boolean {
        if (loaded) initialize(context.applicationContext)
        return loaded
    }

    private external fun initialize(context: Context)
    external fun providers(): String
    external fun inspect(path: ByteArray, tyranoAvailable: Boolean): String?
    external fun createTyranoJob(): Long
    external fun cancelTyranoJob(handle: Long)
    external fun tyranoJobProgress(handle: Long): Int
    external fun destroyTyranoJob(handle: Long)
    external fun prepareTyrano(handle: Long, path: ByteArray, storage: ByteArray, library: ByteArray): String
    external fun manageCache(storage: ByteArray, path: ByteArray?, library: ByteArray, clear: Boolean): Long
    external fun create(): Long
    external fun destroy(handle: Long)
    external fun open(
        handle: Long,
        path: ByteArray,
        selected: ByteArray?,
        storage: ByteArray,
        font: ByteArray,
        library: ByteArray,
    ): String

    external fun tick(handle: Long): Int
    external fun error(handle: Long): String
    external fun setPaused(handle: Long, paused: Boolean): Boolean
    external fun input(
        handle: Long,
        type: Int,
        key: Int,
        unicode: Int,
        x: Double,
        y: Double,
        scroll: Double,
        button: Int,
        pointer: Int,
        cancelled: Boolean,
    )

    external fun pollRequest(handle: Long): String?
    external fun submitResponse(handle: Long, operation: ByteArray, argument: ByteArray): Boolean
    external fun readFrame(handle: Long): Long
    external fun invalidateFrame(handle: Long)
    external fun drawFrame(handle: Long, surface: Surface): Boolean
}
