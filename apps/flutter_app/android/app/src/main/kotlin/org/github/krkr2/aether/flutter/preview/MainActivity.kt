package org.github.krkr2.aether.flutter.preview

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    private var runtimeChannel: MethodChannel? = null
    private var playback: AndroidRuntimePlayback? = null
    private var tyranoPlayback: AndroidTyranoPlayback? = null
    private var foreground = false
    private val gameLibrary by lazy { File(filesDir, "games").apply { mkdirs() } }
    private val folderImporter by lazy { AndroidGameFolderImporter(this, gameLibrary) }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        val preferences = getSharedPreferences("aether_flutter_preview", Context.MODE_PRIVATE)
        val shellKey = "shell"
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "aether/runtime_player")
        runtimeChannel = channel
        val nativeAvailable = NativeRuntime.install(applicationContext)
        val player = if (nativeAvailable) {
            AndroidRuntimePlayback(this, channel, flutterEngine.renderer, gameLibrary, foreground) { url ->
                openExternalUrl(url, allowHttp = true)
            }
        } else null
        playback = player
        val tyrano = AndroidTyranoPlayback(this, flutterEngine.dartExecutor.binaryMessenger, gameLibrary, nativeAvailable)
        flutterEngine.platformViewsController.registry.registerViewFactory(
            AndroidTyranoPlayback.CHANNEL, tyrano,
        )
        tyranoPlayback = tyrano
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "loadShell" -> result.success(preferences.getString(shellKey, null))
                "saveShell" -> {
                    val value = call.arguments as? String
                    if (value == null) {
                        result.error("invalid_settings", null, null)
                    } else {
                        preferences.edit().putString(shellKey, value).apply()
                        result.success(null)
                    }
                }
                "openExternalUrl" -> result.success(openExternalUrl(call.arguments as? String))
                "chooseFolder" -> if (player == null) unavailable(result) else folderImporter.choose(result)
                "chooseArchive" -> result.error("import_unavailable", getString(R.string.archive_import_unavailable), null)
                "nativeSessions" -> if (player == null) result.success(emptyList<String>()) else player.providers(result)
                "cacheUsage", "clearRuntimeCache", "gameCacheUsage", "clearGameCache" -> {
                    val gameCache = call.method == "gameCacheUsage" || call.method == "clearGameCache"
                    val path = if (gameCache) call.arguments as? String ?: call.argument<String>("path") else null
                    when {
                        player == null -> unavailable(result)
                        player.hasActiveSession -> result.error("cache_busy", null, null)
                        gameCache && path.isNullOrEmpty() -> result.error("cache_file_access", null, null)
                        else -> tyrano.manageCache(path, call.method.startsWith("clear"), result)
                    }
                }
                "inspect" -> {
                    val path = call.argument<String>("path")
                    if (player == null) unavailable(result)
                    else if (path.isNullOrEmpty()) result.success(null)
                    else player.inspect(path, tyrano.available, result)
                }
                "open" -> {
                    val path = call.argument<String>("path")
                    if (player == null) unavailable(result)
                    else if (tyrano.cacheBusy) result.error("cache_busy", null, null)
                    else if (path.isNullOrEmpty()) result.error("runtime_player", "The game location is unavailable.", null)
                    else player.open(path, call.argument<String>("launchFile"), result)
                }
                "setPaused" -> if (player == null) unavailable(result) else player.setPaused(call.arguments == true, result)
                "input" -> {
                    (call.arguments as? Map<*, *>)?.let { player?.input(it) }
                    result.success(null)
                }
                "close" -> if (player == null) result.success(null) else player.close(result)
                else -> result.notImplemented()
            }
        }
    }

    override fun onResume() {
        super.onResume()
        foreground = true
        playback?.setForeground(true)
    }

    override fun onPause() {
        foreground = false
        playback?.setForeground(false)
        super.onPause()
    }

    @Suppress("DEPRECATION", "OVERRIDE_DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (!folderImporter.onActivityResult(requestCode, resultCode, data)) {
            super.onActivityResult(requestCode, resultCode, data)
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        runtimeChannel?.setMethodCallHandler(null)
        runtimeChannel = null
        folderImporter.detach()
        playback?.dispose()
        playback = null
        tyranoPlayback?.dispose()
        tyranoPlayback = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    private fun unavailable(result: MethodChannel.Result) {
        result.error("host_unavailable", getString(R.string.runtime_unavailable), null)
    }

    private fun openExternalUrl(value: String?, allowHttp: Boolean = false): Boolean {
        val url = value?.let(Uri::parse) ?: return false
        val allowed = url.scheme == "https" || (allowHttp && url.scheme == "http")
        if (!allowed || url.host.isNullOrEmpty()) return false

        return try {
            startActivity(Intent(Intent.ACTION_VIEW, url))
            true
        } catch (_: ActivityNotFoundException) {
            false
        }
    }
}
