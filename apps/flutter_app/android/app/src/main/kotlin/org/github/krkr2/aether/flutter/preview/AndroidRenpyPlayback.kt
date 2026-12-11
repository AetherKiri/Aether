package org.github.krkr2.aether.flutter.preview

import android.app.Activity
import android.app.ActivityManager
import android.content.ComponentName
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.File
import java.util.concurrent.Executors

internal class AndroidRenpyPlayback(
    private val activity: Activity,
    private val library: File,
    nativeAvailable: Boolean,
    private val otherPlayerActive: () -> Boolean,
) {
    companion object {
        const val CHANNEL = "aether/renpy_player"
        private const val REQUEST = 0x4152
    }

    private class Launch(val reply: MethodChannel.Result) {
        var started = false
        var closing = false
    }

    private val component = ComponentName(activity.packageName, "org.aether.renpy.FlutterRenpyActivity")
    private val main = Handler(Looper.getMainLooper())
    private val processes = activity.getSystemService(ActivityManager::class.java)
    private val worker = Executors.newSingleThreadExecutor()
    private var launch: Launch? = null
    val active: Boolean get() = launch != null
    val available = nativeAvailable && Build.VERSION.SDK_INT >= 26 && runCatching {
        @Suppress("DEPRECATION")
        val info = activity.packageManager.getActivityInfo(component, 0)
        info.enabled && listOf("aether_renpy_runtime.zip", "aether_renpy_runtime.sha256").all { name ->
            activity.assets.open(name).use { true }
        }
    }.getOrDefault(false)

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "available" -> result.success(available)
            "open" -> open(call.arguments, result)
            "close" -> {
                close()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    @Suppress("DEPRECATION")
    private fun open(arguments: Any?, reply: MethodChannel.Result) {
        val settings = arguments as? Map<*, *>
        val path = settings?.get("path") as? String
        when {
            !available -> return reply.error("player_unavailable", null, null)
            path.isNullOrEmpty() -> return reply.error("invalid_project", null, null)
            active || processRunning() || otherPlayerActive() -> return reply.error("session_unavailable", null, null)
        }
        val controlsVisible = settings?.get("touchControls") as? Boolean ?: true
        val controlsLayout = settings?.get("controlLayout") as? String ?: "standard"
        val controlsOpacity = (settings?.get("keyboardOpacity") as? Number)?.toFloat()
            ?.takeIf { it.isFinite() }?.coerceIn(0.2f, 1.0f) ?: 1.0f
        val chinese = settings?.get("chinese") as? Boolean ?: false
        val request = Launch(reply)
        launch = request
        worker.execute {
            val prepared = runCatching {
                val values = JSONObject(NativeRuntime.prepareRenpy(
                    path.toByteArray(), activity.filesDir.absolutePath.toByteArray(), library.absolutePath.toByteArray(),
                ))
                if (values.has("error")) return@runCatching values.getString("error") to null
                val intent = Intent().setComponent(component)
                for (key in listOf("root", "game", "saves", "session")) intent.putExtra(key, values.getString(key))
                intent.putExtra("font", runtimeFont(activity.applicationContext).decodeToString())
                intent.putExtra("renpy_controls_visible", controlsVisible)
                intent.putExtra("renpy_controls_layout", controlsLayout)
                intent.putExtra("renpy_controls_opacity", controlsOpacity)
                intent.putExtra("renpy_controls_chinese", chinese)
                null to intent
            }.getOrElse { error ->
                Log.e("AetherRenpy", "Could not prepare the Ren'Py project", error)
                "session_unavailable" to null
            }
            activity.runOnUiThread {
                if (launch !== request) return@runOnUiThread
                val intent = prepared.second
                if (intent == null) {
                    launch = null
                    reply.error(prepared.first ?: "session_unavailable", null, null)
                    return@runOnUiThread
                }
                try {
                    activity.startActivityForResult(intent, REQUEST)
                    request.started = true
                } catch (error: RuntimeException) {
                    Log.e("AetherRenpy", "Could not open the Ren'Py Activity", error)
                    launch = null
                    reply.error("session_unavailable", null, null)
                }
            }
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST) return false
        val request = launch ?: return true
        completeAfterProcessExit(request, resultCode, data, SystemClock.elapsedRealtime() + 4000)
        return true
    }

    private fun processRunning() = processes?.runningAppProcesses.orEmpty().any {
        it.processName == "${activity.packageName}:renpy"
    }

    private fun completeAfterProcessExit(request: Launch, resultCode: Int, data: Intent?, deadline: Long) {
        if (launch !== request) return
        if (processRunning() && SystemClock.elapsedRealtime() < deadline) {
            // Android can deliver the result before the SDL Activity's teardown has finished.
            main.postDelayed({ completeAfterProcessExit(request, resultCode, data, deadline) }, 50)
            return
        }
        launch = null
        if (resultCode == Activity.RESULT_OK && data != null) {
            request.reply.success(mapOf(
                "firstFrameMillis" to data.getLongExtra("firstFrameMillis", -1),
                "playSeconds" to data.getIntExtra("playSeconds", 0),
                "error" to data.getStringExtra("error"),
            ))
        } else if (request.closing) {
            request.reply.success(null)
        } else {
            request.reply.error("session_unavailable", null, null)
        }
    }

    @Suppress("DEPRECATION")
    private fun close() {
        val request = launch ?: return
        request.closing = true
        if (request.started) {
            activity.finishActivity(REQUEST)
        } else {
            launch = null
            request.reply.success(null)
        }
    }

    fun dispose() {
        close()
        launch = null
        main.removeCallbacksAndMessages(null)
        worker.shutdownNow()
    }
}
