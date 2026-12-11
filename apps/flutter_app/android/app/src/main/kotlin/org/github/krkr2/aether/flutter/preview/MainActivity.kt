package org.github.krkr2.aether.flutter.preview

import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.Context
import android.content.Intent
import android.hardware.input.InputManager
import android.net.Uri
import android.view.InputDevice
import android.view.KeyEvent
import android.view.MotionEvent
import androidx.core.content.FileProvider
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.android.FlutterView
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.File

class MainActivity : FlutterActivity() {
    private companion object {
        const val RUNTIME_DOCUMENT_REQUEST = 30575
    }

    private var runtimeChannel: MethodChannel? = null
    private var flashChannel: MethodChannel? = null
    private var videoChannel: MethodChannel? = null
    private var playback: AndroidRuntimePlayback? = null
    private var saveArchives: AndroidSaveArchives? = null
    private var gameArchives: AndroidGameArchiveImporter? = null
    private var gameMods: AndroidXSystemMods? = null
    private var gameText: AndroidGameText? = null
    private var flashLibrary: AndroidMediaLibrary? = null
    private var videoLibrary: AndroidMediaLibrary? = null
    private var tyranoPlayback: AndroidTyranoPlayback? = null
    private var renpyPlayback: AndroidRenpyPlayback? = null
    private var renpyChannel: MethodChannel? = null
    private var foreground = false
    private var runtimeDocumentResult: ((List<Uri>) -> Unit)? = null
    private val inputManager by lazy { getSystemService(InputManager::class.java) }
    private val gamepadListener = object : InputManager.InputDeviceListener {
        override fun onInputDeviceAdded(deviceId: Int) = Unit
        override fun onInputDeviceChanged(deviceId: Int) = Unit
        override fun onInputDeviceRemoved(deviceId: Int) { playback?.releaseGamepad(deviceId) }
    }
    private val gameLibrary by lazy { File(filesDir, "games").apply { mkdirs() } }
    private val folderImporter by lazy {
        AndroidGameFolderImporter(this, gameLibrary, preserveSourceName = { root ->
            NativeRuntime.inspect(root.path.toByteArray(), false, false, null)
                ?.let { JSONObject(it).optString("runtime") } == "n2system"
        })
    }
    private val launchFileBrowser = AndroidLaunchFileBrowser(this)
    private val mediaActive: Boolean
        get() = flashLibrary?.hasActiveSession == true || videoLibrary?.hasActiveSession == true

    private fun gamePlaybackBusy(): Boolean =
        playback?.hasActiveSession == true || renpyPlayback?.active == true ||
            tyranoPlayback?.hasActiveSession == true || tyranoPlayback?.cacheBusy == true ||
            AndroidSaveArchives.gameBusy || gameArchives?.busy == true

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
                openMajiroManual = ::openMajiroManual,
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
            val flash = AndroidMediaLibrary(this, AndroidMediaLibrary.Kind.FLASH, flashPlayer) {
                gamePlaybackBusy() || videoLibrary?.hasActiveSession == true
            }
            flashLibrary = flash
            flashChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "aether/flash_library").also {
                it.setMethodCallHandler(flash::handle)
            }
            val videoPlayer = if (NativeVideo.available()) {
                AndroidVideoPlayback(this, flutterEngine.renderer, foreground)
            } else null
            val video = AndroidMediaLibrary(this, AndroidMediaLibrary.Kind.VIDEO, videoPlayer) {
                gamePlaybackBusy() || flashLibrary?.hasActiveSession == true
            }
            videoLibrary = video
            videoChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "aether/video_library").also {
                it.setMethodCallHandler(video::handle)
            }
        }
        val tyrano = AndroidTyranoPlayback(this, flutterEngine.dartExecutor.binaryMessenger, gameLibrary, nativeAvailable)
        flutterEngine.platformViewsController.registry.registerViewFactory(
            AndroidTyranoPlayback.CHANNEL, tyrano,
        )
        tyranoPlayback = tyrano
        val renpy = AndroidRenpyPlayback(this, gameLibrary, nativeAvailable) {
            player?.hasActiveSession == true || mediaActive || tyrano.cacheBusy ||
                AndroidSaveArchives.gameBusy
        }
        renpyPlayback = renpy
        renpyChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, AndroidRenpyPlayback.CHANNEL).also {
            it.setMethodCallHandler(renpy::handle)
        }
        val archivesLinked = nativeAvailable && NativeRuntime.saveArchivesLinked()
        val archives = if (archivesLinked) AndroidGameArchiveImporter(this, gameLibrary, ::chooseRuntimeDocuments)
        else null
        gameArchives = archives
        val mods = if (nativeAvailable) AndroidXSystemMods(this, gameLibrary, ::chooseRuntimeDocument) {
            gamePlaybackBusy()
        } else null
        gameMods = mods
        val text = if (nativeAvailable) AndroidGameText(this, gameLibrary, ::chooseRuntimeDocument) else null
        gameText = text
        val saves = if (archivesLinked) {
            AndroidSaveArchives(applicationContext, gameLibrary, ::chooseRuntimeDocument) {
                player?.hasActiveSession == true || mediaActive || renpy.active ||
                    tyrano.hasActiveSession || tyrano.cacheBusy || archives?.busy == true || AndroidXSystemMods.gameBusy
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
                "gameArchivesAvailable" -> result.success(archives != null)
                "chooseArchive" -> when {
                    archives == null -> result.error("import_unavailable", getString(R.string.archive_import_unavailable), null)
                    gamePlaybackBusy() || mediaActive -> result.error("import_busy", getString(R.string.import_busy), null)
                    else -> archives.choose(result)
                }
                "inspectArchive", "extractArchive" -> if (archives == null) unavailable(result) else {
                    val extract = call.method == "extractArchive"
                    val arguments = call.arguments as? Map<*, *>
                    val destination = arguments?.get("destinationPath").takeIf { extract }
                    val layout = arguments?.get("layout")
                    val conflict = arguments?.get("conflict")
                    if (destination != null && (destination !is String || destination.isEmpty() ||
                            (layout != "direct" && layout != "strip") ||
                            conflict !in setOf("keep", "skip", "stop", "replace"))) {
                        result.error("archive_import_failed", getString(R.string.archive_import_failed), null)
                    } else {
                        val placement = (destination as? String)?.let {
                            AndroidGameArchiveImporter.SharedPlacement(it, layout as String, conflict as String)
                        }
                        archives.inspect(
                            arguments?.get("archiveToken") as? String, arguments?.get("password") as? String,
                            extract, placement, result,
                        )
                    }
                }
                "archiveProgress" -> result.success(archives?.progress() ?: -1)
                "cancelArchive" -> {
                    archives?.cancel()
                    result.success(null)
                }
                "discardGameArchive" -> {
                    archives?.discard(call.arguments as? String)
                    result.success(null)
                }
                "nativeSessions" -> if (player == null) result.success(emptyList<String>()) else player.providers(result)
                "chooseGameFont", "chooseGameTextTransfer" ->
                    if (text == null) result.notImplemented() else text.choose(call.method == "chooseGameTextTransfer", result)
                "gameTextSettings", "setGameEncoding", "importGameFont", "resetGameFont", "gameFontPreview",
                "importGameTextTransfer", "clearGameTextTransfer" ->
                    if (text == null) result.notImplemented() else text.process(
                        call.method, call.argument<String>("path"), call.argument<String>("runtime"),
                        call.argument<String>(if (call.method in setOf("importGameFont", "importGameTextTransfer"))
                            "sourcePath" else "encoding"), result,
                    )
                "xsystemModsAvailable" -> if (mods == null) result.success(false) else mods.available(
                    call.argument<String>("path"), call.argument<String>("runtime"), result,
                )
                "xsystemMods" -> if (mods == null) unavailable(result) else mods.manage(
                    call.argument<String>("path"), call.argument<String>("runtime"),
                    call.argument<String>("operation"), call.argument<String>("modId"), result,
                )
                "installXsystemMod" -> if (mods == null) unavailable(result) else mods.choose(
                    call.argument<String>("path"), call.argument<String>("runtime"),
                    call.argument<Boolean>("folder") == true, result,
                )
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
                "recoverLegacyMinoriSaves" -> {
                    val arguments = call.arguments as? Map<*, *>
                    if (saves == null) unavailable(result)
                    else if (arguments == null) result.error("unsafe_path", null, null)
                    else saves.recoverMinori(arguments, result)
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
                        player.hasActiveSession || mediaActive || renpy.active || AndroidSaveArchives.gameBusy ->
                            result.error("cache_busy", null, null)
                        gameCache && path.isNullOrEmpty() -> result.error("cache_file_access", null, null)
                        else -> tyrano.manageCache(path, call.method.startsWith("clear"), result)
                    }
                }
                "inspect" -> {
                    val path = call.argument<String>("path")
                    if (player == null) unavailable(result)
                    else if (path.isNullOrEmpty()) result.success(null)
                    else player.inspect(path, call.argument<String>("previousRuntime"), tyrano.available, renpy.available,
                        result, call.argument<String>(LEGACY_TEXT_ENCODING_ARGUMENT),
                        startupScript = call.argument<Any>("startupScript") as? String)
                }
                "frameEnhancementCapabilities" -> if (player == null) {
                    result.success(mapOf("presets" to emptyList<String>(), "stages" to emptyList<String>()))
                } else player.frameEnhancementCapabilities(result)
                "gameRenderScaling", "gameRenderSettings" -> if (player == null) result.success(null) else
                    player.gameRenderSettings(call.argument<String>("path"), call.method == "gameRenderScaling", result)
                "launchFileOptions" -> if (player == null) unavailable(result) else
                    player.launchFileOptions(call.argument<String>("path"), result)
                "readLegacyGameCards" -> if (player == null) unavailable(result) else player.readLegacyGameCards(result)
                "validateLaunchFile" -> {
                    val suggestion = call.argument<String>("suggestion")
                    if (player == null) unavailable(result)
                    else player.validateLaunchFile(call.argument<String>("path"),
                        suggestion ?: call.argument<String>("selectedPath"), suggestion != null,
                        call.argument<String>("portableEntry"), result)
                }
                "chooseLaunchFile" -> {
                    val path = call.argument<String>("path")
                    if (player == null) unavailable(result)
                    else if (path.isNullOrEmpty()) result.success(null)
                    else launchFileBrowser.choose(path, player::listLaunchFiles, result)
                }
                "open" -> {
                    val path = call.argument<String>("path")
                    if (player == null) unavailable(result)
                    else if (AndroidXSystemMods.gameBusy) result.error("mod_busy", null, null)
                    else if (AndroidSaveArchives.gameBusy) result.error("save_busy", null, null)
                    else if (archives?.busy == true) result.error("import_busy", getString(R.string.import_busy), null)
                    else if (mediaActive) result.error("runtime_player", "A media session is already open.", null)
                    else if (renpy.active) result.error("runtime_player", "A Ren'Py session is already open.", null)
                    else if (tyrano.cacheBusy) result.error("cache_busy", null, null)
                    else if (path.isNullOrEmpty()) result.error("runtime_player", "The game location is unavailable.", null)
                    else {
                        // Android can consume the first navigation key when leaving touch mode.
                        focusRuntimeViewIfNeeded()
                        player.open(
                            path, call.argument<String>("launchFile"), call.argument<String>("runtime"),
                            call.argument<Any>("pluginLoadMode") as? String,
                            AndroidRuntimePlayback.RenderPreferences(
                                call.argument<String>("gameScalingOverride"), call.argument<String>("defaultGameScaling"),
                                call.argument<String>("gameOutputResolutionOverride"),
                                call.argument<String>("defaultGameOutputResolution"),
                                call.argument<Map<*, *>>("frameEnhancement"),
                                call.argument<Map<*, *>>("appFrameEnhancement"),
                            ), result, startupScript = call.argument<Any>("startupScript") as? String,
                        )
                    }
                }
                "setPaused" -> if (player == null) unavailable(result) else player.setPaused(call.arguments == true, result)
                "setOutputViewport" -> result.success(player?.setOutputViewport(
                    call.argument<Number>("session"), call.argument<Number>("width"), call.argument<Number>("height"),
                ) == true)
                "runtimePlatformReady" -> {
                    player?.platformReady(call.arguments as? Number)
                    result.success(null)
                }
                "runtimeFormPreview" -> {
                    player?.runtimeFormPreview(call.argument<Number>("session"),
                        call.argument<Number>("slot"), call.argument<Number>("requestId"))
                    result.success(null)
                }
                "siglusControllerBlock" -> {
                    val arguments = call.arguments as? Map<*, *>
                    val session = when (val value = arguments?.get("session")) {
                        is Int -> value.toLong()
                        is Long -> value
                        else -> null
                    }
                    val blocked = arguments?.get("blocked") as? Boolean
                    if (session != null && blocked != null) player?.setSiglusControllerBlocked(session, blocked)
                    result.success(null)
                }
                "majiroWindowCommand" -> {
                    player?.majiroWindowCommand(call.argument<Number>("session"), call.argument<String>("command"))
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
                "gameTextInputEdit" -> {
                    val values = call.arguments as? Map<*, *>
                    if (player == null || values == null) result.success(null)
                    else player.editTextInput(values, result)
                }
                "xsystemModifier" -> {
                    val values = call.arguments as? Map<*, *>
                    if (player == null || values == null) result.success(mapOf("ok" to false))
                    else player.xsystemModifier(values, result)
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
        videoLibrary?.setForeground(true)
    }

    override fun onPause() {
        foreground = false
        playback?.setForeground(false)
        flashLibrary?.setForeground(false)
        videoLibrary?.setForeground(false)
        super.onPause()
    }

    private fun focusRuntimeViewIfNeeded() {
        if (currentFocus == null) {
            findViewById<FlutterView>(FLUTTER_VIEW_ID)?.requestFocus()
        }
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        val player = playback
        if (player?.gamepadKey(event) == true) return true
        if (player?.hasActiveSession == true && event.action == KeyEvent.ACTION_DOWN &&
            event.isFromSource(InputDevice.SOURCE_KEYBOARD)) {
            focusRuntimeViewIfNeeded()
        }
        return super.dispatchKeyEvent(event)
    }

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
            val documents = if (resultCode == RESULT_OK && data != null) {
                buildList {
                    data.data?.let { add(it) }
                    data.clipData?.let { clips ->
                        for (index in 0 until clips.itemCount) {
                            clips.getItemAt(index).uri?.let { add(it) }
                        }
                    }
                }.distinct()
            } else emptyList()
            complete?.invoke(documents)
            return
        }
        if (renpyPlayback?.onActivityResult(requestCode, resultCode, data) != true &&
            !folderImporter.onActivityResult(requestCode, resultCode, data) &&
            flashLibrary?.onActivityResult(requestCode, resultCode, data) != true &&
            videoLibrary?.onActivityResult(requestCode, resultCode, data) != true) {
            super.onActivityResult(requestCode, resultCode, data)
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        launchFileBrowser.cancel()
        runtimeChannel?.setMethodCallHandler(null)
        runtimeChannel = null
        flashChannel?.setMethodCallHandler(null)
        flashChannel = null
        flashLibrary?.detach()
        flashLibrary = null
        videoChannel?.setMethodCallHandler(null)
        videoChannel = null
        videoLibrary?.detach()
        videoLibrary = null
        saveArchives?.detach()
        saveArchives = null
        gameArchives?.detach()
        gameArchives = null
        gameText?.detach()
        gameText = null
        gameMods?.detach()
        gameMods = null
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

    private fun chooseRuntimeDocument(intent: Intent, complete: (Uri?) -> Unit) {
        chooseRuntimeDocuments(intent) { documents -> complete(documents.firstOrNull()) }
    }

    @Suppress("DEPRECATION")
    private fun chooseRuntimeDocuments(intent: Intent, complete: (List<Uri>) -> Unit) {
        if (runtimeDocumentResult != null) {
            complete(emptyList())
            return
        }
        runtimeDocumentResult = complete
        try {
            startActivityForResult(intent, RUNTIME_DOCUMENT_REQUEST)
        } catch (_: ActivityNotFoundException) {
            runtimeDocumentResult = null
            complete(emptyList())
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

    private fun openMajiroManual(manual: AndroidMajiroManual.Staged): Boolean = try {
        val uri = FileProvider.getUriForFile(this, "$packageName.siglus_share", manual.file)
        val view = Intent(Intent.ACTION_VIEW).setDataAndType(uri, manual.mime)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        view.clipData = ClipData.newRawUri(manual.file.name, uri)
        startActivity(Intent.createChooser(view, null))
        true
    } catch (_: ActivityNotFoundException) {
        false
    } catch (_: IllegalArgumentException) {
        false
    } catch (_: SecurityException) {
        false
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
