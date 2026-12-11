package org.github.krkr2.aether.flutter.preview

import android.app.Activity
import android.content.Context
import android.graphics.Color
import android.os.Build
import android.webkit.WebView
import android.widget.FrameLayout
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import org.aether.tyrano.TyranoHost
import org.json.JSONObject
import java.io.File
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

internal class AndroidTyranoPlayback(
    private val activity: Activity,
    private val messenger: BinaryMessenger,
    private val library: File,
    nativeAvailable: Boolean,
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
    companion object {
        const val CHANNEL = "aether/tyrano_player"
    }

    private val channel = MethodChannel(messenger, CHANNEL)
    private val preparations = Executors.newSingleThreadExecutor { task ->
        Thread(task, "AetherTyranoPreparation")
    }
    private val views = mutableSetOf<TyranoView>()
    val hasActiveSession: Boolean get() = views.any { it.isActive }
    var cacheBusy = false
        private set
    val available = nativeAvailable &&
        (Build.VERSION.SDK_INT < Build.VERSION_CODES.O || WebView.getCurrentWebViewPackage() != null)

    init {
        channel.setMethodCallHandler { call, result ->
            if (call.method == "available") result.success(available) else result.notImplemented()
        }
    }

    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val path = (args as? Map<*, *>)?.get("path") as? String
        val view = TyranoView(
            activity, context, MethodChannel(messenger, "$CHANNEL/$viewId"),
            preparations, library, path, available, AndroidSaveArchives.gameBusy,
            onDisposed = { views.remove(it) },
        )
        views.add(view)
        return view
    }

    fun manageCache(path: String?, clear: Boolean, result: MethodChannel.Result) {
        if (cacheBusy || hasActiveSession || AndroidSaveArchives.gameBusy) {
            result.error("cache_busy", null, null)
            return
        }
        cacheBusy = true
        val storage = activity.filesDir.absolutePath.toByteArray()
        val managed = library.absolutePath.toByteArray()
        preparations.execute {
            val bytes = NativeRuntime.manageCache(storage, path?.toByteArray(), managed, clear)
            activity.runOnUiThread {
                cacheBusy = false
                if (bytes < 0) result.error("cache_file_access", null, null)
                else result.success(bytes)
            }
        }
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        views.toList().forEach(TyranoView::dispose)
        preparations.shutdown()
    }

    private class TyranoView(
        private val activity: Activity,
        context: Context,
        private val channel: MethodChannel,
        preparations: ExecutorService,
        library: File,
        path: String?,
        available: Boolean,
        saveBusy: Boolean,
        private val onDisposed: (TyranoView) -> Unit,
    ) : PlatformView {
        private val container = FrameLayout(context).apply { setBackgroundColor(Color.BLACK) }
        private var host: TyranoHost? = null
        private var job = 0L
        private var phase = "preparing"
        private var failure: String? = null
        private var paused = false
        val isActive: Boolean get() = phase == "preparing" || phase == "loading" || phase == "ready"

        init {
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "state" -> {
                        poll()
                        val reply = mutableMapOf<String, Any>("phase" to phase)
                        failure?.let { reply["error"] = it }
                        if (phase == "preparing" && job != 0L) {
                            val progress = NativeRuntime.tyranoJobProgress(job)
                            if (progress >= 0) reply["progress"] = progress
                        }
                        result.success(reply)
                    }
                    "setPaused" -> {
                        paused = call.arguments == true
                        host?.setPaused(paused)
                        result.success(null)
                    }
                    "input" -> {
                        val event = call.arguments as? Map<*, *>
                        val json = event?.let { runCatching { JSONObject(it).toString() }.getOrNull() }
                        if (json == null) {
                            result.error("invalid_input", null, null)
                        } else {
                            if (phase == "ready" && !paused) host?.sendInput(json)
                            result.success(null)
                        }
                    }
                    "close" -> {
                        close()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
            when {
                saveBusy -> fail("save_busy")
                !available -> fail("player_unavailable")
                path.isNullOrEmpty() -> fail("invalid_project")
                else -> prepare(path, library, preparations)
            }
        }

        private fun prepare(path: String, library: File, preparations: ExecutorService) {
            val handle = NativeRuntime.createTyranoJob()
            if (handle == 0L) {
                fail("session_unavailable")
                return
            }
            job = handle
            val appStorage = activity.filesDir.absolutePath.toByteArray()
            val managed = library.absolutePath.toByteArray()
            preparations.execute {
                val ready = runCatching {
                    JSONObject(NativeRuntime.prepareTyrano(handle, path.toByteArray(), appStorage, managed))
                }.getOrNull()
                activity.runOnUiThread {
                    NativeRuntime.destroyTyranoJob(handle)
                    job = 0
                    if (phase != "preparing") return@runOnUiThread
                    if (ready == null || ready.has("error")) {
                        fail(ready?.optString("error") ?: "invalid_project")
                        return@runOnUiThread
                    }
                    val next = TyranoHost.createInView(
                        activity, container, ready.getString("entry"), ready.getString("storage"),
                    )
                    host = next
                    if (next.error.isNotEmpty()) {
                        fail(next.error)
                        return@runOnUiThread
                    }
                    phase = "loading"
                    if (paused) next.setPaused(true)
                }
            }
        }

        private fun poll() {
            val player = host ?: return
            while (true) {
                val event = player.poll().takeIf(String::isNotEmpty)?.let(::JSONObject) ?: return
                when (event.optString("type")) {
                    "ready" -> phase = "ready"
                    "close" -> {
                        close()
                        return
                    }
                    "error" -> {
                        fail(event.optString("value", "session_unavailable"))
                        return
                    }
                }
            }
        }

        private fun fail(message: String) {
            close()
            failure = message
            phase = "error"
        }

        private fun close() {
            if (job != 0L) NativeRuntime.cancelTyranoJob(job)
            host?.close()
            host = null
            phase = "closed"
        }

        override fun getView() = container

        override fun dispose() {
            close()
            channel.setMethodCallHandler(null)
            onDisposed(this)
        }
    }
}
