package org.github.krkr2.aether.flutter.preview

import android.view.Surface

internal object NativeFlash {
    external fun rendererAvailable(): Boolean
    external fun create(): Long
    external fun destroy(handle: Long)
    external fun open(handle: Long, path: ByteArray, storage: ByteArray, font: ByteArray): Boolean
    external fun openWithLegacy(handle: Long, path: ByteArray, storage: ByteArray,
                                legacyStorage: ByteArray, font: ByteArray): Boolean
    external fun tick(handle: Long, elapsed: Double): Boolean
    external fun setPaused(handle: Long, paused: Boolean)
    external fun input(handle: Long, kind: Int, x: Double, y: Double, code: Int, unicode: Int): Boolean
    external fun size(handle: Long): Long
    external fun draw(handle: Long, surface: Surface): Boolean
    external fun error(handle: Long): ByteArray?
    external fun audio(handle: Long, samples: FloatArray): Boolean
}
