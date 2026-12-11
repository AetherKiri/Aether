package org.github.krkr2.aether.flutter.preview

import android.content.Context
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.util.AtomicFile
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.IOException

internal class AndroidRuntimePlayback(
    context: Context,
    private val channel: MethodChannel,
    private val textures: TextureRegistry,
    private val library: File,
    initialForeground: Boolean,
    private val openRuntimeUrl: (String) -> Unit,
) {
    private class Session(val texture: TextureRegistry.SurfaceProducer) {
        // Texture registry and callbacks belong to the Flutter platform thread.
        var surfaceAvailable = true
        var closing = false

        // Native playback and frames belong to the owner thread.
        var handle = 0L
        var paused = false
        var frameInFlight = false
        var lastSize = 0L
        var renderFailures = 0
    }

    private val application = context.applicationContext
    private val main = Handler(Looper.getMainLooper())
    private val thread = HandlerThread("AetherRuntime").apply { start() }
    private val owner = Handler(thread.looper)
    private var currentTexture: Session? = null
    val hasActiveSession: Boolean get() = currentTexture != null
    private var disposed = false
    private var session: Session? = null
    private var foreground = initialForeground

    private val fontPath by lazy {
        val fontName = "aetherkiri-runtime-cjk.otf"
        val dest = File(application.filesDir, "runtime-fonts/$fontName")
        if (!dest.isFile) {
            val file = AtomicFile(dest)
            val output = file.startWrite()
            try {
                application.assets.open(fontName).use { input -> input.copyTo(output) }
                file.finishWrite(output)
            } catch (error: IOException) {
                file.failWrite(output)
                throw error
            }
        }
        dest.absolutePath.toByteArray()
    }

    fun providers(result: MethodChannel.Result) {
        owner.post {
            val providerIds = JSONArray(NativeRuntime.providers()).values()
            main.post { result.success(providerIds) }
        }
    }

    fun inspect(path: String, tyranoAvailable: Boolean, result: MethodChannel.Result) {
        owner.post {
            val inspected = NativeRuntime.inspect(path.toByteArray(), tyranoAvailable)?.let { JSONObject(it).values() }
            main.post { result.success(inspected) }
        }
    }

    fun open(path: String, selected: String?, result: MethodChannel.Result) {
        if (currentTexture != null) {
            result.error("runtime_player", "A game is already open.", null)
            return
        }
        val next = Session(textures.createSurfaceProducer())
        currentTexture = next
        next.texture.setCallback(object : TextureRegistry.SurfaceProducer.Callback {
            override fun onSurfaceAvailable() {
                next.surfaceAvailable = true
                owner.post {
                    if (session === next) NativeRuntime.invalidateFrame(next.handle)
                }
            }

            override fun onSurfaceCleanup() {
                next.surfaceAvailable = false
            }
        })
        owner.post {
            session = next
            next.handle = NativeRuntime.create()
            if (next.handle == 0L) {
                openFailed(next, result, "Could not create a game session.")
                return@post
            }
            val reply = try {
                JSONObject(NativeRuntime.open(
                    next.handle, path.toByteArray(), selected?.toByteArray(),
                    application.filesDir.absolutePath.toByteArray(), fontPath,
                    library.absolutePath.toByteArray(),
                ))
            } catch (error: IOException) {
                openFailed(next, result, error.localizedMessage ?: "Could not read the runtime font.")
                return@post
            }
            val route = reply.optJSONObject("route")?.values()
            if (!reply.getBoolean("started")) {
                openFailed(next, result, reply.stringOrNull("message") ?: "Could not open the game.", route)
                return@post
            }
            if (!NativeRuntime.setPaused(next.handle, !foreground)) {
                openFailed(next, result, error(next), route)
                return@post
            }
            main.post {
                result.success(mapOf("textureId" to next.texture.id(), "session" to next.texture.id(), "route" to route))
            }
            owner.post { tick(next) }
        }
    }

    fun setForeground(active: Boolean) {
        owner.post {
            foreground = active
            val playing = session ?: return@post
            if (!NativeRuntime.setPaused(playing.handle, playing.paused || !active)) {
                finish(playing, error(playing))
            } else if (active) {
                NativeRuntime.invalidateFrame(playing.handle)
            }
        }
    }

    fun setPaused(paused: Boolean, result: MethodChannel.Result) {
        owner.post {
            val playing = session
            val changed = playing != null && NativeRuntime.setPaused(playing.handle, paused || !foreground)
            if (changed) playing.paused = paused
            val message = if (!changed && playing != null) error(playing) else "The game session is unavailable."
            main.post {
                if (changed) result.success(null) else result.error("runtime_player", message, null)
            }
        }
    }

    fun input(values: Map<*, *>) {
        owner.post {
            val playing = session ?: return@post
            fun number(key: String) = values[key] as? Number ?: 0
            NativeRuntime.input(
                playing.handle, number("type").toInt(), number("key").toInt(),
                number("unicode").toInt(), number("x").toDouble(), number("y").toDouble(),
                number("scroll").toDouble(), number("button").toInt(), number("pointer").toInt(),
                values["cancelled"] == true,
            )
        }
    }

    fun close(result: MethodChannel.Result) {
        val next = currentTexture
        if (next != null) next.closing = true
        owner.post {
            if (next != null) closeNative(next)
            main.post {
                if (next != null) releaseTexture(next)
                result.success(null)
            }
        }
    }

    fun dispose() {
        disposed = true
        currentTexture?.let(::releaseTexture)
        owner.post {
            session?.let(::closeNative)
            thread.quitSafely()
        }
    }

    private fun tick(playing: Session) {
        if (session !== playing) return
        when (NativeRuntime.tick(playing.handle)) {
            NativeRuntime.FAILED -> finish(playing, error(playing))
            NativeRuntime.FINISHED -> finish(playing, null)
            NativeRuntime.PLAYING -> {
                if (foreground && !playing.frameInFlight) {
                    when (val size = NativeRuntime.readFrame(playing.handle)) {
                        -1L -> finish(playing, "Could not allocate the game's video frame.")
                        0L -> Unit
                        else -> present(playing, size)
                    }
                }
                pollRequests(playing)
            }
        }
        if (session === playing) owner.postDelayed({ tick(playing) }, if (foreground) 16 else 100)
    }

    private fun present(playing: Session, size: Long) {
        val width = (size ushr 32).toInt()
        val height = size.toInt()
        playing.frameInFlight = true
        main.post {
            val surface = if (currentTexture === playing && playing.surfaceAvailable && !playing.closing) {
                runCatching {
                    if (playing.texture.width != width || playing.texture.height != height) {
                        playing.texture.setSize(width, height)
                    }
                    playing.texture.surface
                }.getOrNull()
            } else null
            owner.post draw@{
                if (session !== playing) return@draw
                playing.frameInFlight = false
                if (surface == null || !foreground) return@draw
                if (!NativeRuntime.drawFrame(playing.handle, surface)) {
                    if (++playing.renderFailures >= 120) finish(playing, "Could not present the game's video frame.")
                    return@draw
                }
                playing.renderFailures = 0
                if (size != playing.lastSize) {
                    playing.lastSize = size
                    main.post {
                        if (currentTexture === playing && !playing.closing) {
                            channel.invokeMethod("frameSize", mapOf("width" to width, "height" to height))
                        }
                    }
                }
            }
        }
    }

    private fun pollRequests(playing: Session) {
        if (session !== playing) return
        repeat(16) {
            val request = NativeRuntime.pollRequest(playing.handle)?.let(::JSONObject) ?: return
            val operation = request.getString("operation")
            val argument = request.getString("argument")
            when (operation) {
                "dialog" -> requestDialog(playing, argument)
                "runtime_end" -> {
                    finish(playing, null)
                    return
                }
                // The mobile player stays embedded when the game changes desktop window mode.
                "runtime_window_mode" -> Unit
                "runtime_open_url" -> main.post {
                    if (currentTexture === playing && !playing.closing) openRuntimeUrl(argument)
                }
                else -> {
                    finish(playing, "This runtime requested an unavailable Android service ($operation).")
                    return
                }
            }
        }
    }

    private fun requestDialog(playing: Session, argument: String) {
        main.post {
            if (currentTexture !== playing || playing.closing) return@post
            val payload = mapOf("session" to playing.texture.id(), "argument" to argument)
            channel.invokeMethod("runtimeDialog", payload, object : MethodChannel.Result {
                override fun success(result: Any?) = respond(result == true)
                override fun error(code: String, message: String?, details: Any?) = respond(false)
                override fun notImplemented() = respond(false)

                private fun respond(confirmed: Boolean) {
                    owner.post {
                        if (session === playing) {
                            val response = if (confirmed) "result=1&text=" else "result=0&text="
                            NativeRuntime.submitResponse(playing.handle, "dialog".toByteArray(), response.toByteArray())
                        }
                    }
                }
            })
        }
    }

    private fun openFailed(next: Session, result: MethodChannel.Result, message: String, route: Any? = null) {
        closeNative(next)
        main.post {
            releaseTexture(next)
            result.error("runtime_player", message, route)
        }
    }

    private fun finish(playing: Session, message: String?) {
        closeNative(playing)
        main.post {
            if (currentTexture !== playing) return@post
            releaseTexture(playing)
            if (!disposed && !playing.closing) channel.invokeMethod("ended", message)
        }
    }

    private fun closeNative(playing: Session) {
        if (session !== playing) return
        session = null
        if (playing.handle != 0L) NativeRuntime.destroy(playing.handle)
        playing.handle = 0L
    }

    private fun releaseTexture(playing: Session) {
        if (currentTexture !== playing) return
        currentTexture = null
        playing.texture.setCallback(null)
        playing.texture.release()
    }

    private fun error(playing: Session): String = JSONObject(NativeRuntime.error(playing.handle))
        .stringOrNull("message") ?: "The game session could not continue."
}

private fun JSONObject.stringOrNull(key: String): String? = if (isNull(key)) null else getString(key)

private fun JSONObject.values(): Map<String, Any?> = keys().asSequence().associateWith { jsonValue(get(it)) }

private fun JSONArray.values(): List<Any?> = (0 until length()).map { jsonValue(get(it)) }

private fun jsonValue(value: Any): Any? = when (value) {
    JSONObject.NULL -> null
    is JSONObject -> value.values()
    is JSONArray -> value.values()
    else -> value
}
