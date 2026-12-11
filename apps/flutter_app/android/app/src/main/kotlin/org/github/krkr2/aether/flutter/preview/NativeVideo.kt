package org.github.krkr2.aether.flutter.preview

import android.view.Surface

internal object NativeVideo {
    external fun catalog(root: ByteArray, relative: ByteArray, query: Int): ByteArray?
    external fun available(): Boolean

    // Calls below require available() and run on the session's serial playback thread.
    external fun create(): Long
    external fun destroy(handle: Long)
    external fun open(handle: Long, path: ByteArray): Boolean
    external fun tick(handle: Long, elapsedMs: Int)
    external fun setPaused(handle: Long, paused: Boolean)
    external fun seek(handle: Long, positionMs: Long): Boolean
    external fun setRate(handle: Long, rate: Double): Boolean
    external fun rate(handle: Long): Double
    // [aether_video_status, positionMs, durationMs, seekable (0 or 1)]
    external fun state(handle: Long): LongArray
    // [width, height, serial] when a frame is available.
    external fun frameInfo(handle: Long): LongArray?
    external fun draw(handle: Long, surface: Surface): Boolean
    external fun error(handle: Long): ByteArray?
    external fun subtitleTracks(handle: Long): ByteArray?
    external fun selectedSubtitle(handle: Long): Int
    external fun selectSubtitle(handle: Long, track: Int): Boolean
    external fun subtitleText(handle: Long): ByteArray?
}
