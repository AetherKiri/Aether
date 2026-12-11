package org.github.krkr2.aether.flutter.preview

import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.hardware.input.InputManager
import android.net.Uri
import android.view.KeyEvent
import android.view.MotionEvent
import androidx.core.content.FileProvider
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    private companion object {
        const val RUNTIME_DOCUMENT_REQUEST = 30575
    }

    private var runtimeChannel: MethodChannel? = null
    private var flashChannel: MethodChannel? = null
    private var playback: AndroidRuntimePlayback? = null
    private var saveArchives: AndroidSaveArchives? = null
    private var flashLibrary: AndroidFlashLibrary? = null
    private var tyranoPlayback: AndroidTyranoPlayback? = null
    private var renpyPlayback: AndroidRenpyPlayback? = null
    private var renpyChannel: MethodChannel? = null
    private var foreground = false
    private var runtimeDocumentResult: ((Uri?) -> Unit)? = null
    private val inputManager by lazy { getSystemService(InputManager::class.java) }
    private val gamepadListener = object : InputManager.InputDeviceListener {
        override fun onInputDeviceAdded(deviceId: Int) = Unit
        override fun onInputDeviceChanged(deviceId: Int) = Unit
        override fun onInputDeviceRemoved(deviceId: Int) { playback?.releaseGamepad(deviceId) }
    }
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
            val libraryTitle = title
            AndroidRuntimePlayback(
                this, channel, flutterEngine.renderer, gameLibrary, foreground, ::chooseRuntimeDocument,
                ::shareSiglus, ::setRuntimeFullscreen, ::softPalWindowGeometry,
                setRuntimeCaption = { caption -> title = caption ?: libraryTitle },
            ) { url ->
                openExternalUrl(url, allowHttp = true)
            }
        } else null
        playback = player
        if (player != null) inputManager.registerInputDeviceListener(gamepadListener, null)
        if (nativeAvailable) {
            val flashPlayer = if (NativeRuntime.flashPlaybackLinked()) {
                AndroidFlashPlayback(this, flutterEngine.renderer, foreground)
            } else null
            val library = AndroidFlashLibrary(this, flashPlayer) {
                player?.hasActiveSession == true || renpyPlayback?.active == true || AndroidSaveArchives.gameBusy
            }
            flashLibrary = library
            flashChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "aether/flash_library").also {
                it.setMethodCallHandler(library::handle)
            }
        }
        val tyrano = AndroidTyranoPlayback(this, flutterEngine.dartExecutor.binaryMessenger, gameLibrary, nativeAvailable)
        flutterEngine.platformViewsController.registry.registerViewFactory(
            AndroidTyranoPlayback.CHANNEL, tyrano,
        )
        tyranoPlayback = tyrano
        val renpy = AndroidRenpyPlayback(this, gameLibrary, nativeAvailable) {
            player?.hasActiveSession == true || flashLibrary?.hasActiveSession == true || tyrano.cacheBusy ||
                AndroidSaveArchives.gameBusy
        }
        renpyPlayback = renpy
        renpyChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, AndroidRenpyPlayback.CHANNEL).also {
            it.setMethodCallHandler(renpy::handle)
        }
        val saves = if (nativeAvailable && NativeRuntime.saveArchivesLinked()) {
            AndroidSaveArchives(applicationContext, gameLibrary, ::chooseRuntimeDocument) {
                player?.hasActiveSession == true || flashLibrary?.hasActiveSession == true || renpy.active ||
                    tyrano.hasActiveSession || tyrano.cacheBusy
            }
        } else null
        saveArchives = saves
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
                "saveArchivesAvailable" -> result.success(saves != null)
                "chooseSaveArchive" -> if (saves == null) unavailable(result) else saves.choose(result)
                "previousSaveBackup" -> if (saves == null) unavailable(result) else saves.previousBackup(
                    call.argument<String>("path"), result,
                )
                "createSaveArchive", "restoreSaveArchive" -> {
                    val arguments = call.arguments as? Map<*, *>
                    if (saves == null) unavailable(result)
                    else if (arguments == null) result.error("save_location_unavailable", null, null)
                    else saves.exchange(arguments, call.method == "restoreSaveArchive", result)
                }
                "presentSaveArchive" -> if (saves == null) unavailable(result) else saves.present(
                    call.argument<String>("archiveId"), call.argument<Boolean>("previous") == true, result,
                )
                "discardSaveExport" -> if (saves == null) result.success(null) else saves.discard(call.arguments as? String, result)
                "cacheUsage", "clearRuntimeCache", "gameCacheUsage", "clearGameCache" -> {
                    val gameCache = call.method == "gameCacheUsage" || call.method == "clearGameCache"
                    val path = if (gameCache) call.arguments as? String ?: call.argument<String>("path") else null
                    when {
                        player == null -> unavailable(result)
                        player.hasActiveSession || renpy.active || AndroidSaveArchives.gameBusy ->
                            result.error("cache_busy", null, null)
                        gameCache && path.isNullOrEmpty() -> result.error("cache_file_access", null, null)
                        else -> tyrano.manageCache(path, call.method.startsWith("clear"), result)
                    }
                }
                "inspect" -> {
                    val path = call.argument<String>("path")
                    if (player == null) unavailable(result)
                    else if (path.isNullOrEmpty()) result.success(null)
                    else player.inspect(path, call.argument<String>("previousRuntime"), tyrano.available, renpy.available, result)
                }
                "open" -> {
                    val path = call.argument<String>("path")
                    if (player == null) unavailable(result)
                    else if (AndroidSaveArchives.gameBusy) result.error("save_busy", null, null)
                    else if (flashLibrary?.hasActiveSession == true) result.error("runtime_player", "A Flash session is already open.", null)
                    else if (renpy.active) result.error("runtime_player", "A Ren'Py session is already open.", null)
                    else if (tyrano.cacheBusy) result.error("cache_busy", null, null)
                    else if (path.isNullOrEmpty()) result.error("runtime_player", "The game location is unavailable.", null)
                    else player.open(path, call.argument<String>("launchFile"), call.argument<String>("runtime"), result)
                }
                "setPaused" -> if (player == null) unavailable(result) else player.setPaused(call.arguments == true, result)
                "runtimePlatformReady" -> {
                    player?.platformReady(call.arguments as? Number)
                    result.success(null)
                }
                "runtimeFormPreview" -> {
                    player?.runtimeFormPreview(call.argument<Number>("session"),
                        call.argument<Number>("slot"), call.argument<Number>("requestId"))
                    result.success(null)
                }
                "softPalNameChanged" -> {
                    player?.softPalNameChanged(call.argument<Number>("session"), call.argument<String>("argument"))
                    result.success(null)
                }
                "input" -> {
                    (call.arguments as? Map<*, *>)?.let { player?.input(it) }
                    result.success(null)
                }
                "siglusSavePreview" -> if (player == null) unavailable(result) else player.saveSiglusSharePreview(
                    call.argument<Number>("session"), call.argument<String>("previewId"), result,
                )
                "siglusPad" -> {
                    val button = call.argument<Number>("button")
                    player?.virtualSiglusButton(
                        call.argument<Number>("session"), button?.toInt(), call.argument<Boolean>("down") == true,
                    )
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
        flashLibrary?.setForeground(true)
    }

    override fun onPause() {
        foreground = false
        playback?.setForeground(false)
        flashLibrary?.setForeground(false)
        super.onPause()
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean =
        playback?.gamepadKey(event) == true || super.dispatchKeyEvent(event)

    override fun dispatchGenericMotionEvent(event: MotionEvent): Boolean =
        playback?.gamepadMotion(event) == true || super.dispatchGenericMotionEvent(event)

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (!hasFocus) playback?.releaseGamepad()
    }

    @Suppress("DEPRECATION", "OVERRIDE_DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == RUNTIME_DOCUMENT_REQUEST) {
            val complete = runtimeDocumentResult
            runtimeDocumentResult = null
            complete?.invoke(data?.data?.takeIf { resultCode == RESULT_OK })
            return
        }
        if (renpyPlayback?.onActivityResult(requestCode, resultCode, data) != true &&
            !folderImporter.onActivityResult(requestCode, resultCode, data) &&
            flashLibrary?.onActivityResult(requestCode, resultCode, data) != true) {
            super.onActivityResult(requestCode, resultCode, data)
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        runtimeChannel?.setMethodCallHandler(null)
        runtimeChannel = null
        flashChannel?.setMethodCallHandler(null)
        flashChannel = null
        flashLibrary?.detach()
        flashLibrary = null
        saveArchives?.detach()
        saveArchives = null
        folderImporter.detach()
        runtimeDocumentResult = null
        inputManager.unregisterInputDeviceListener(gamepadListener)
        playback?.dispose()
        playback = null
        tyranoPlayback?.dispose()
        tyranoPlayback = null
        renpyChannel?.setMethodCallHandler(null)
        renpyChannel = null
        renpyPlayback?.dispose()
        renpyPlayback = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    private fun unavailable(result: MethodChannel.Result) {
        result.error("host_unavailable", getString(R.string.runtime_unavailable), null)
    }

    @Suppress("DEPRECATION")
    private fun chooseRuntimeDocument(intent: Intent, complete: (Uri?) -> Unit) {
        if (runtimeDocumentResult != null) {
            complete(null)
            return
        }
        runtimeDocumentResult = complete
        try {
            startActivityForResult(intent, RUNTIME_DOCUMENT_REQUEST)
        } catch (_: ActivityNotFoundException) {
            runtimeDocumentResult = null
            complete(null)
        }
    }

    private fun shareSiglus(text: String, screenshot: File?) {
        val send = Intent(Intent.ACTION_SEND).setType(if (screenshot == null) "text/plain" else "image/png")
        if (text.isNotEmpty()) send.putExtra(Intent.EXTRA_TEXT, text)
        if (screenshot != null) {
            val uri = FileProvider.getUriForFile(this, "$packageName.siglus_share", screenshot)
            send.putExtra(Intent.EXTRA_STREAM, uri)
            send.clipData = ClipData.newRawUri(screenshot.name, uri)
            send.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        try {
            startActivity(Intent.createChooser(send, null))
        } catch (_: ActivityNotFoundException) {
            screenshot?.delete()
        }
    }

    private fun setRuntimeFullscreen(fullscreen: Boolean) {
        val controller = WindowCompat.getInsetsController(window, window.decorView)
        if (fullscreen) {
            controller.systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            controller.hide(WindowInsetsCompat.Type.systemBars())
        } else {
            controller.show(WindowInsetsCompat.Type.systemBars())
        }
    }

    @Suppress("DEPRECATION")
    private fun softPalWindowGeometry(): String {
        val origin = IntArray(2)
        window.decorView.getLocationOnScreen(origin)
        val metrics = android.util.DisplayMetrics()
        windowManager.defaultDisplay.getRealMetrics(metrics)
        return "monitor_width=${metrics.widthPixels}&monitor_height=${metrics.heightPixels}" +
            "&window_x=${origin[0]}&window_y=${origin[1]}&monitor_x=0&monitor_y=0"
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
