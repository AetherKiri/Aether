package org.github.krkr2.aether.flutter.preview

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import java.io.File
import java.io.IOException

internal class AndroidFlashPlayback(
    context: Context,
    private val textures: TextureRegistry,
    initialForeground: Boolean,
) : AndroidMediaPlayback {
    private class Session(val texture: TextureRegistry.SurfaceProducer) {
        val id = texture.id()
        var surfaceAvailable = true
        var closing = false

        var handle = 0L
        var width = 0
        var height = 0
        var paused = false
        var pageActive = true
        var framePending = false
        var scheduled = false
        var lastTick = 0L
        var failure: String? = null
        var drawFailures = 0
        var audio: FlashAudio? = null

        fun reply() = mapOf("textureId" to id, "width" to width, "height" to height, "paused" to paused)
    }

    private val application = context.applicationContext
    private val main = Handler(Looper.getMainLooper())
    private val thread = HandlerThread("AetherFlash").apply { start() }
    private val owner = Handler(thread.looper)
    private var current: Session? = null
    private var session: Session? = null
    private var foreground = initialForeground
    private val rendererAvailable by lazy { NativeFlash.rendererAvailable() }
    override val hasActiveSession get() = current != null

    private val font by lazy { runtimeFont(application) }

    override fun availability(result: MethodChannel.Result) {
        owner.post {
            val available = rendererAvailable
            main.post { result.success(available) }
        }
    }

    override fun open(movie: File, progressKey: String, legacyPosition: Long, flashStorage: AndroidFlashStorage?, result: MethodChannel.Result) {
        if (current != null) {
            result.error("flash_playback_failed", "A Flash session is already open.", null)
            return
        }
        val saveBank = flashStorage?.writable ?: File(movie.parentFile, "savedata/flash")
        val next = Session(textures.createSurfaceProducer())
        current = next
        next.texture.setCallback(object : TextureRegistry.SurfaceProducer.Callback {
            override fun onSurfaceAvailable() {
                next.surfaceAvailable = true
                owner.post { if (session === next) present(next) }
            }

            override fun onSurfaceCleanup() {
                next.surfaceAvailable = false
            }
        })
        owner.post {
            session = next
            if (rendererAvailable) next.handle = NativeFlash.create()
            val opened = try {
                val previousBank = flashStorage?.legacy
                val path = movie.absolutePath.toByteArray()
                val storage = saveBank.absolutePath.toByteArray()
                next.handle != 0L && if (previousBank == null) {
                    NativeFlash.open(next.handle, path, storage, font)
                } else {
                    NativeFlash.openWithLegacy(next.handle, path, storage, previousBank.absolutePath.toByteArray(), font)
                }
            } catch (_: IOException) {
                false
            }
            val size = if (opened) NativeFlash.size(next.handle) else 0L
            if (size == 0L) {
                val reason = if (rendererAvailable) error(next) else "No compatible Flash GPU renderer is available."
                destroy(next)
                main.post {
                    releaseTexture(next)
                    result.error("flash_playback_failed", reason, null)
                }
                return@post
            }
            next.width = (size ushr 32).toInt()
            next.height = size.toInt()
            next.audio = FlashAudio.create()
            applyPause(next)
            val reply = next.reply()
            main.post { result.success(reply) }
            present(next)
        }
    }

    override fun setForeground(active: Boolean) {
        owner.post {
            foreground = active
            session?.let(::applyPause)
        }
    }

    override fun handle(method: String, id: Long?, arguments: Map<*, *>, result: MethodChannel.Result) {
        val selected = current?.takeIf { it.id == id && !it.closing }
        if (selected == null) {
            result.success(null)
            return
        }
        if (method == "closeFlash") selected.closing = true
        owner.post {
            if (session !== selected) {
                main.post { result.success(null) }
                return@post
            }
            var reply: Map<String, Any>? = null
            when (method) {
                "closeFlash" -> destroy(selected)
                "flashState" -> reply = selected.reply()
                "pauseFlash" -> {
                    selected.paused = arguments["paused"] == true
                    applyPause(selected)
                    reply = selected.reply()
                }
                "flashForeground" -> {
                    selected.pageActive = arguments["active"] == true
                    applyPause(selected)
                }
                "flashInput" -> if (active(selected)) {
                    fun number(key: String): Number = arguments[key] as? Number ?: 0
                    val kind = number("kind").toInt()
                    if (kind in 1..7 && !NativeFlash.input(
                            selected.handle, kind, number("x").toDouble(), number("y").toDouble(),
                            number("code").toInt(), number("unicode").toInt(),
                        )) fail(selected)
                }
            }
            val failure = if (method == "flashState" || method == "pauseFlash") selected.failure else null
            main.post {
                if (method == "closeFlash") releaseTexture(selected)
                if (failure == null) result.success(reply) else result.error("flash_playback_failed", failure, null)
            }
        }
    }

    override fun dispose() {
        current?.let(::releaseTexture)
        owner.post {
            session?.let(::destroy)
            thread.quitSafely()
        }
    }

    private fun active(playing: Session) = foreground && playing.pageActive && !playing.paused && playing.failure == null

    private fun applyPause(playing: Session) {
        val active = active(playing)
        NativeFlash.setPaused(playing.handle, !active)
        playing.audio?.setPlaying(active)
        playing.lastTick = System.nanoTime()
        if (active) schedule(playing)
    }

    private fun schedule(playing: Session) {
        if (playing.scheduled) return
        playing.scheduled = true
        owner.postDelayed({
            playing.scheduled = false
            if (session === playing && active(playing)) tick(playing)
        }, 16)
    }

    private fun tick(playing: Session) {
        val now = System.nanoTime()
        val elapsed = ((now - playing.lastTick) / 1_000_000.0).coerceIn(0.0, 100.0)
        playing.lastTick = now
        if (!NativeFlash.tick(playing.handle, elapsed)) {
            fail(playing)
            return
        }
        playing.audio?.fill(playing.handle)
        present(playing)
        schedule(playing)
    }

    private fun present(playing: Session) {
        if (!foreground || playing.width == 0 || playing.framePending) return
        playing.framePending = true
        main.post {
            val surface = if (current === playing && playing.surfaceAvailable && !playing.closing) {
                runCatching {
                    if (playing.texture.width != playing.width || playing.texture.height != playing.height) {
                        playing.texture.setSize(playing.width, playing.height)
                    }
                    playing.texture.surface
                }.getOrNull()
            } else null
            owner.post {
                playing.framePending = false
                if (session === playing && foreground && surface != null) {
                    if (NativeFlash.draw(playing.handle, surface)) playing.drawFailures = 0
                    else if (++playing.drawFailures >= 120) fail(playing, "Could not present the Flash frame.")
                }
            }
        }
    }

    private fun error(playing: Session) = NativeFlash.error(playing.handle)?.toString(Charsets.UTF_8)
        ?: "Could not play this Flash game."

    private fun fail(playing: Session, reason: String = error(playing)) {
        playing.failure = reason
        applyPause(playing)
    }

    private fun destroy(playing: Session) {
        session = null
        playing.audio?.release()
        NativeFlash.destroy(playing.handle)
        playing.handle = 0L
    }

    private fun releaseTexture(playing: Session) {
        if (current !== playing) return
        current = null
        playing.texture.setCallback(null)
        playing.texture.release()
    }
}

private class FlashAudio(private val track: AudioTrack) {
    private val samples = FloatArray(2 * 1024)
    private var offset = samples.size
    private var available = true

    fun setPlaying(active: Boolean) {
        if (!available) return
        try {
            if (active) track.play() else track.pause()
        } catch (_: IllegalStateException) {
            release()
        }
    }

    fun fill(handle: Long) {
        if (!available) return
        if (offset == samples.size) {
            if (!NativeFlash.audio(handle, samples)) return
            offset = 0
        }
        val written = track.write(samples, offset, samples.size - offset, AudioTrack.WRITE_NON_BLOCKING)
        if (written >= 0) offset += written else release()
    }

    fun release() {
        if (!available) return
        available = false
        track.release()
    }

    companion object {
        fun create(): FlashAudio? {
            val channels = AudioFormat.CHANNEL_OUT_STEREO
            val encoding = AudioFormat.ENCODING_PCM_FLOAT
            val minimum = AudioTrack.getMinBufferSize(44100, channels, encoding)
            if (minimum <= 0) return null
            return runCatching {
                val track = AudioTrack.Builder()
                    .setAudioAttributes(AudioAttributes.Builder().setUsage(AudioAttributes.USAGE_GAME).build())
                    .setAudioFormat(AudioFormat.Builder().setSampleRate(44100).setEncoding(encoding).setChannelMask(channels).build())
                    .setTransferMode(AudioTrack.MODE_STREAM)
                    .setBufferSizeInBytes(maxOf(minimum, 16 * 1024))
                    .build()
                if (track.state == AudioTrack.STATE_INITIALIZED) FlashAudio(track)
                else { track.release(); null }
            }.getOrNull()
        }
    }
}

internal data class AndroidFlashStorage(val writable: File, val legacy: File?)

@Synchronized
internal fun ownedFlashStorage(
    sourceDirectory: File,
    relative: String,
    directorySource: Boolean,
    movie: File,
    filesDir: File,
): AndroidFlashStorage {
    val saveDirectory = File(sourceDirectory, "savedata")
    val rootBank = checkedFlashPath(File(saveDirectory, "flash"))
    if (!directorySource) return AndroidFlashStorage(rootBank, adjacentFlashSaveBank(movie, filesDir))

    val parentMarker = checkedFlashPath(File(saveDirectory, ".flash-layout-by-parent"))
    val sharedMarker = checkedFlashPath(File(saveDirectory, ".flash-layout-source-wide"))
    val hasParentLayout = isFlashLayoutMarker(parentMarker)
    val hasSharedLayout = isFlashLayoutMarker(sharedMarker)
    val byParent = when {
        hasParentLayout && hasSharedLayout -> throw IOException("Conflicting Flash storage layouts")
        hasParentLayout -> true
        hasSharedLayout -> false
        else -> {
            val names = if (rootBank.exists()) {
                rootBank.list() ?: throw IOException("Could not read Flash storage")
            } else emptyArray()
            val alreadyPlayed = names.any { !it.startsWith(".aether-flash-stage-") }
            if (!saveDirectory.isDirectory && !saveDirectory.mkdirs()) throw IOException("Could not create Flash storage")
            val marker = if (alreadyPlayed) sharedMarker else parentMarker
            if (!marker.createNewFile()) throw IOException("Could not record Flash storage layout")
            !alreadyPlayed
        }
    }
    if (!byParent) {
        // Existing objects have opaque keys. Preserve the old bank without
        // seeding a key that another parent may already use.
        return AndroidFlashStorage(rootBank, null)
    }
    val parent = relative.substringBeforeLast('/', "")
    val writable = if (parent.isEmpty()) {
        rootBank
    } else {
        checkedFlashPath(File(saveDirectory, "flash-parents/${documentIdentity(parent)}"))
    }
    return AndroidFlashStorage(writable, adjacentFlashSaveBank(movie, filesDir))
}

private fun isFlashLayoutMarker(marker: File): Boolean {
    if (!marker.exists()) return false
    if (!marker.isFile) throw IOException("Invalid Flash storage layout")
    return true
}

private fun checkedFlashPath(path: File): File {
    if (path.canonicalFile != path) throw IOException("The Flash storage is redirected")
    return path
}

internal fun adjacentFlashSaveBank(movie: File, filesDir: File): File? = runCatching {
    val parent = movie.parentFile ?: return null
    val bank = File(parent, "savedata/flash")
    val root = filesDir.canonicalPath + File.separator
    bank.takeIf { it.path.startsWith(root) && it.canonicalFile == it && it.isDirectory }
}.getOrNull()
