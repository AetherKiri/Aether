package org.github.krkr2.aether.flutter.preview

import android.content.Context
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import org.json.JSONArray
import java.io.File

internal class AndroidVideoPlayback(
    context: Context,
    private val textures: TextureRegistry,
    initialForeground: Boolean,
) : AndroidMediaPlayback {
    // The main thread owns Flutter textures. The playback thread owns the
    // native decoder, sound output, captions, and progress for each session.
    private class Session(val texture: TextureRegistry.SurfaceProducer, val progressKey: String) {
        val id = texture.id()
        var opening = true
        @Volatile var closing = false
        @Volatile var surfaceAvailable = true
        @Volatile var surfaceEpoch = 0L

        var handle = 0L
        var width = 0
        var height = 0
        var pageActive = true
        var pausedByUser = false
        var scheduled = false
        var framePending = false
        var presentedEpoch = -1L
        var presentedSerial: Long? = null
        var lastTick = 0L
        var lastSave = 0L
        var drawFailures = 0
        var presentationError: String? = null
        var subtitleTracks = emptyList<Map<String, Any>>()
    }

    private data class State(val status: Long, val position: Long, val duration: Long, val seekable: Boolean)

    private val application = context.applicationContext
    private val progress by lazy { application.getSharedPreferences("aether_video_progress", Context.MODE_PRIVATE) }
    private val main = Handler(Looper.getMainLooper())
    private val thread = HandlerThread("AetherVideo").apply { start() }
    private val owner = Handler(thread.looper)
    @Volatile private var current: Session? = null
    @Volatile private var foreground = initialForeground
    @Volatile private var disposed = false
    private var session: Session? = null

    override val hasActiveSession get() = current != null

    override fun availability(result: MethodChannel.Result) {
        if (disposed) {
            result.success(false)
            return
        }
        owner.post {
            val available = NativeVideo.available()
            main.post { result.success(available && !disposed) }
        }
    }

    override fun open(movie: File, progressKey: String, legacyPosition: Long, flashStorage: AndroidFlashStorage?, result: MethodChannel.Result) {
        if (disposed) {
            result.error(ERROR, "The video player is unavailable.", null)
            return
        }
        val previous = current
        if (previous == null) {
            start(movie, progressKey, legacyPosition, result)
            return
        }
        if (previous.opening || previous.closing) {
            result.error(ERROR, "The previous video is still opening or closing.", null)
            return
        }
        // Replay of a nonseekable movie uses openVideo again. Finish the old
        // session and unregister its texture before allocating a replacement.
        previous.closing = true
        owner.post {
            destroy(previous)
            main.post {
                releaseTexture(previous)
                if (disposed) result.error(ERROR, "The video player is unavailable.", null)
                else start(movie, progressKey, legacyPosition, result)
            }
        }
    }

    private fun start(movie: File, progressKey: String, legacyPosition: Long, result: MethodChannel.Result) {
        val texture = runCatching {
            textures.createSurfaceProducer(TextureRegistry.SurfaceLifecycle.resetInBackground)
        }.getOrElse {
            result.error(ERROR, "The video texture could not be created.", null)
            return
        }
        val next = Session(texture, progressKey)
        current = next
        next.texture.setCallback(object : TextureRegistry.SurfaceProducer.Callback {
            override fun onSurfaceAvailable() {
                next.surfaceEpoch++
                next.surfaceAvailable = true
                owner.post { if (session === next) present(next) }
            }

            override fun onSurfaceCleanup() {
                next.surfaceAvailable = false
                next.surfaceEpoch++
            }
        })
        owner.post {
            session = next
            next.handle = if (NativeVideo.available()) NativeVideo.create() else 0L
            val path = movie.absolutePath.toByteArray()
            if (next.handle == 0L || !NativeVideo.open(next.handle, path)) {
                openFailed(next, result, failure(next, "The video could not be opened."))
                return@post
            }
            val initial = state(next)
            val resume = progress.getLong(progressKey, legacyPosition)
            if (resume > RESUME_THRESHOLD && initial.seekable && resume < initial.duration &&
                initial.duration - resume >= COMPLETION_THRESHOLD &&
                !NativeVideo.seek(next.handle, resume) && !NativeVideo.open(next.handle, path)) {
                openFailed(next, result, failure(next, "The video could not be opened."))
                return@post
            }
            val frame = NativeVideo.frameInfo(next.handle)
            if (frame == null || next.closing) {
                openFailed(next, result, "The initial video frame is unavailable.")
                return@post
            }
            next.width = frame[0].toInt()
            next.height = frame[1].toInt()
            next.subtitleTracks = readSubtitleTracks(next)
            next.lastSave = System.nanoTime()
            applyPause(next)
            val reply = snapshot(next)
            main.post {
                if (current === next && !next.closing) {
                    next.opening = false
                    result.success(reply)
                } else {
                    result.success(null)
                }
            }
        }
    }

    override fun handle(method: String, id: Long?, arguments: Map<*, *>, result: MethodChannel.Result) {
        val playing = current?.takeIf { it.id == id && !it.closing && !it.opening }
        if (playing == null) {
            result.success(null)
            return
        }
        if (method == "closeVideo") {
            playing.closing = true
            owner.post {
                destroy(playing)
                main.post {
                    releaseTexture(playing)
                    result.success(null)
                }
            }
            return
        }
        if (method !in VIDEO_METHODS) {
            result.notImplemented()
            return
        }
        owner.post {
            if (session !== playing || playing.closing) {
                main.post { result.success(null) }
                return@post
            }
            var error: String? = playing.presentationError
            if (error == null) {
                when (method) {
                    "pauseVideo" -> {
                        playing.pausedByUser = arguments["paused"] == true
                        applyPause(playing)
                        if (playing.pausedByUser) saveProgress(playing)
                    }
                    "videoForeground" -> {
                        playing.pageActive = arguments["active"] == true
                        applyPause(playing)
                        if (!playing.pageActive) saveProgress(playing)
                    }
                    "seekVideo" -> {
                        val position = (arguments["position"] as? Number)?.toLong()
                        if (position == null || !NativeVideo.seek(playing.handle, position)) {
                            error = failure(playing, "The video could not seek.")
                        } else {
                            applyPause(playing)
                            saveProgress(playing)
                        }
                    }
                    "setVideoRate" -> {
                        val rate = (arguments["rate"] as? Number)?.toDouble()
                        // Advance elapsed playback at the old speed before switching.
                        if (rate != null && visible(playing) && !playing.pausedByUser) tick(playing)
                        if (rate == null || !NativeVideo.setRate(playing.handle, rate)) {
                            error = failure(playing, "The video playback speed could not be changed.")
                        }
                    }
                    "selectVideoSubtitle" -> (arguments["track"] as? Number)?.toInt()?.let { track ->
                        NativeVideo.selectSubtitle(playing.handle, track)
                    }
                }
            }
            val state = state(playing)
            if (state.status == FAILED && error == null) error = failure(playing, "The video could not be played.")
            val reply = if (error == null) snapshot(playing, state) else null
            main.post {
                if (current !== playing || playing.closing) result.success(null)
                else if (error != null) result.error(ERROR, error, null)
                else result.success(reply)
            }
        }
    }

    override fun setForeground(active: Boolean) {
        if (disposed) return
        foreground = active
        owner.post {
            session?.takeUnless { it.closing }?.let { playing ->
                applyPause(playing)
                if (!active) saveProgress(playing)
            }
        }
    }

    override fun forgetProgress(progressKey: String) {
        if (!disposed) owner.post { progress.edit().putLong(progressKey, 0).apply() }
    }

    override fun dispose() {
        if (disposed) return
        disposed = true
        val previous = current
        previous?.closing = true
        owner.post {
            session?.let(::destroy)
            if (previous != null) main.post { releaseTexture(previous) }
            thread.quitSafely()
        }
    }

    private fun visible(playing: Session) = foreground && playing.pageActive && !playing.closing

    private fun applyPause(playing: Session) {
        val active = visible(playing) && !playing.pausedByUser && playing.presentationError == null
        NativeVideo.setPaused(playing.handle, !active)
        playing.lastTick = System.nanoTime()
        present(playing)
        if (active) schedule(playing)
    }

    private fun schedule(playing: Session) {
        if (playing.scheduled) return
        playing.scheduled = true
        owner.postDelayed({
            playing.scheduled = false
            if (session === playing && visible(playing) && !playing.pausedByUser && playing.presentationError == null) {
                tick(playing)
            }
        }, 16)
    }

    private fun tick(playing: Session) {
        val now = System.nanoTime()
        val elapsed = (now - playing.lastTick) / MILLIS
        NativeVideo.tick(playing.handle, elapsed.coerceIn(0, 250).toInt())
        playing.lastTick = if (elapsed > 250) now else playing.lastTick + elapsed * MILLIS
        val state = state(playing)
        present(playing)
        if (state.status == ENDED || now - playing.lastSave >= 5_000 * MILLIS) {
            saveProgress(playing, state)
            playing.lastSave = now
        }
        if (state.status == PLAYING) schedule(playing)
    }

    private fun present(playing: Session) {
        if (!visible(playing) || !playing.surfaceAvailable || playing.framePending) return
        val (nativeWidth, nativeHeight, serial) = NativeVideo.frameInfo(playing.handle) ?: return
        val width = nativeWidth.toInt()
        val height = nativeHeight.toInt()
        playing.width = width
        playing.height = height
        val epoch = playing.surfaceEpoch
        if (playing.presentedEpoch == epoch && playing.presentedSerial == serial) return
        playing.framePending = true
        main.post {
            val surface = if (current === playing && playing.surfaceAvailable && playing.surfaceEpoch == epoch && !playing.closing) {
                runCatching {
                    if (playing.texture.width != width || playing.texture.height != height) {
                        playing.texture.setSize(width, height)
                    }
                    playing.texture.surface.takeIf { it.isValid }
                }.getOrNull()
            } else null
            owner.post frameReady@{
                playing.framePending = false
                if (session !== playing || !visible(playing)) return@frameReady
                if (playing.surfaceEpoch != epoch) {
                    present(playing)
                    return@frameReady
                }
                val latest = NativeVideo.frameInfo(playing.handle)
                if (latest != null && (latest[0] != nativeWidth || latest[1] != nativeHeight)) {
                    present(playing)
                } else if (surface != null && latest != null && playing.surfaceAvailable) {
                    if (NativeVideo.draw(playing.handle, surface)) {
                        playing.presentedEpoch = epoch
                        playing.presentedSerial = latest[2]
                        playing.drawFailures = 0
                    } else if (++playing.drawFailures >= 120) {
                        playing.presentationError = "Could not present the video frame."
                        NativeVideo.setPaused(playing.handle, true)
                    }
                }
            }
        }
    }

    private fun state(playing: Session): State {
        val (status, position, duration, seekable) = NativeVideo.state(playing.handle)
        return State(status, position, duration, seekable != 0L)
    }

    private fun snapshot(playing: Session, state: State = state(playing)): Map<String, Any> = mapOf(
        "textureId" to playing.id, "width" to playing.width, "height" to playing.height,
        "position" to state.position, "duration" to state.duration, "seekable" to state.seekable,
        "paused" to (state.status == PAUSED), "ended" to (state.status == ENDED),
        "rate" to NativeVideo.rate(playing.handle),
        "subtitleTracks" to playing.subtitleTracks, "subtitleTrack" to NativeVideo.selectedSubtitle(playing.handle),
        "caption" to NativeVideo.subtitleText(playing.handle)?.toString(Charsets.UTF_8).orEmpty(),
    )

    private fun readSubtitleTracks(playing: Session): List<Map<String, Any>> {
        val json = NativeVideo.subtitleTracks(playing.handle)?.toString(Charsets.UTF_8) ?: return emptyList()
        val tracks = runCatching { JSONArray(json) }.getOrNull() ?: return emptyList()
        return (0 until tracks.length()).mapNotNull { index ->
            val item = tracks.optJSONObject(index) ?: return@mapNotNull null
            val id = item.optInt("id")
            if (id <= 0) return@mapNotNull null
            mapOf("id" to id, "name" to item.optString("name"), "embedded" to item.optBoolean("embedded"))
        }
    }

    private fun saveProgress(playing: Session, state: State = state(playing)) {
        if (state.status == FAILED) return
        val edit = progress.edit()
        if (state.status == ENDED || (state.duration > 0 && state.duration - state.position < COMPLETION_THRESHOLD)) {
            edit.putLong(playing.progressKey, 0).apply()
        } else if (state.seekable) {
            edit.putLong(playing.progressKey, state.position).apply()
        }
    }

    private fun failure(playing: Session, fallback: String): String {
        if (playing.handle == 0L) return fallback
        return NativeVideo.error(playing.handle)?.toString(Charsets.UTF_8) ?: fallback
    }

    private fun openFailed(playing: Session, result: MethodChannel.Result, message: String) {
        destroy(playing, save = false)
        main.post {
            releaseTexture(playing)
            result.error(ERROR, message, null)
        }
    }

    private fun destroy(playing: Session, save: Boolean = true) {
        if (session !== playing) return
        if (playing.handle != 0L) {
            if (save && playing.width > 0) saveProgress(playing)
            NativeVideo.destroy(playing.handle)
            playing.handle = 0L
        }
        session = null
    }

    private fun releaseTexture(playing: Session) {
        if (current !== playing) return
        current = null
        playing.texture.setCallback(null)
        playing.texture.release()
    }

    private companion object {
        const val ERROR = "video_playback_failed"
        const val PLAYING = 1L
        const val PAUSED = 2L
        const val ENDED = 3L
        const val FAILED = 4L
        const val MILLIS = 1_000_000L
        const val RESUME_THRESHOLD = 2_000L
        const val COMPLETION_THRESHOLD = 15_000L
        val VIDEO_METHODS = setOf("videoState", "pauseVideo", "videoForeground", "seekVideo", "setVideoRate", "selectVideoSubtitle")
    }
}
