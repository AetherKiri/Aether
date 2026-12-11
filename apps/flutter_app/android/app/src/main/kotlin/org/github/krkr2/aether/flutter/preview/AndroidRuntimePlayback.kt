package org.github.krkr2.aether.flutter.preview

import android.content.ClipData
import android.content.ClipboardManager
import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.util.Log
import android.util.TypedValue
import android.view.InputDevice
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.ViewConfiguration
import android.widget.Toast
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.ByteArrayOutputStream
import java.io.OutputStream
import java.nio.ByteBuffer
import java.util.concurrent.Executors
import java.util.concurrent.Future

internal class AndroidRuntimePlayback(
    private val context: Context,
    private val channel: MethodChannel,
    private val textures: TextureRegistry,
    private val library: File,
    initialForeground: Boolean,
    private val chooseRuntimeDocument: (Intent, (Uri?) -> Unit) -> Unit,
    private val shareSiglus: (String, File?) -> Unit,
    private val setRuntimeFullscreen: (Boolean) -> Unit,
    private val softPalWindowGeometry: () -> String,
    private val setRuntimeCaption: (String?) -> Unit,
    private val openMajiroManual: (AndroidMajiroManual.Staged) -> Boolean,
    private val openRuntimeUrl: (String) -> Unit,
) {
    class RenderPreferences(
        val scalingOverride: String?,
        val defaultScaling: String?,
        val resolutionOverride: String?,
        val defaultResolution: String?,
        val frameEnhancement: Map<*, *>?,
        val appFrameEnhancement: Map<*, *>?,
    )

    private companion object {
        // Native engine state can outlive an Activity. Recreated Activities
        // must close and reopen their sessions on the same native thread.
        val owner by lazy { Handler(HandlerThread("AetherRuntime").apply { start() }.looper) }
        val documents by lazy { Executors.newCachedThreadPool() }
        // An immediate load must wait for an earlier save to finish publishing.
        val majiroDocumentTransfers by lazy { Executors.newSingleThreadExecutor() }
        const val GAME_CARDS_MAX_BYTES = 1024 * 1024
        const val EXHIBIT_PROFILE_MAX_BYTES = 1024 * 1024
        val exhibitAspectModes = setOf("contain", "native", "cover", "stretch")
        const val SIGLUS_CAPTURE_MAX_BYTES = 128L * 1024 * 1024
        const val KEY_DOWN = 5
        const val KEY_UP = 6
        val yurisDialogFields = Regex("^([^\\t]*)\\t([\\s\\S]*)\\t([^\\t]*)\\t([^\\t]*)$")
    }

    private class SiglusSharePreview(val id: String, val png: ByteArray)
    private class SiglusControllerFocus(val blocked: Boolean)

    private class MajiroForm {
        var previewSlot: Long? = null
        var previewRequestId = 0L
    }

    private class Session(val texture: TextureRegistry.SurfaceProducer) {
        // Texture registry and callbacks belong to the Flutter platform thread.
        var surfaceAvailable = true
        @Volatile var surfaceGeneration = 0L
        @Volatile var closing = false
        var fullscreen = false
        var hasRuntimeCaption = false
        var siglusSharePreview: SiglusSharePreview? = null
        @Volatile var siglusFlutterFocus = SiglusControllerFocus(false)

        // Native playback and frames belong to the owner thread.
        var handle = 0L
        @Volatile var nativeClosed = false
        @Volatile var paused = false
        @Volatile var platformReady = true
        var kirikiriAlertVisible = false
        var pendingKirikiriEnd: (() -> Unit)? = null
        var supportsGameTextInput = false
        var isEntisGls = false
        var isMajiro = false
        var isNexas = false
        var exhibitGame: String? = null
        var screenshotPending = false
        var isEscude = false
        var isYuris = false
        var isCatSystem2 = false
        var isKirikiri = false
        var isArtemis = false
        @Volatile var isSiglus = false
        var majiroGame: File? = null
        var majiroFiles: AndroidMajiroDocuments? = null
        var majiroForm: MajiroForm? = null
        var softPalFiles: AndroidSoftPalDocuments? = null
        var softPalHttp: Future<*>? = null
        @Volatile var siglusNativeFocus = SiglusControllerFocus(false)
        @Volatile var siglusExporting = false
        val siglusGamepad = SiglusGamepad { code, pressed ->
            NativeRuntime.siglusKey(handle, code, pressed)
        }
        var frameInFlight = false
        var lastSize = 0L
        var lastOutputSize = 0L
        var viewportSize = 0L
        var renderFailures = 0
        var lastEnhancementStatus = 0
    }

    private val application = context.applicationContext
    private var legacyWheelFactor = 0
    private val main = Handler(Looper.getMainLooper())
    private var currentTexture: Session? = null
    val hasActiveSession: Boolean get() = currentTexture != null
    private var disposed = false
    private var session: Session? = null
    @Volatile private var foreground = initialForeground

    private val fontPath by lazy { runtimeFont(application, withFallbacks = true) }
    private val exhibitAspects by lazy {
        application.getSharedPreferences("exhibit_aspect", Context.MODE_PRIVATE)
    }
    private val siglusBindings by lazy {
        application.getSharedPreferences("siglus_gamepad", Context.MODE_PRIVATE)
    }

    fun providers(result: MethodChannel.Result) {
        owner.post {
            NativeRuntime.prepareMagesData(application)
            val providerIds = JSONArray(NativeRuntime.providers()).values()
            main.post { result.success(providerIds) }
        }
    }

    fun inspect(path: String, previousRuntime: String?, tyranoAvailable: Boolean, renpyAvailable: Boolean,
                result: MethodChannel.Result, legacyTextEncoding: String? = null,
                startupScript: String? = null) {
        owner.post {
            NativeRuntime.prepareMagesData(application)
            val location = path.toByteArray()
            val previous = previousRuntime?.toByteArray()
            val response = if (startupScript.isNullOrEmpty()) {
                NativeRuntime.inspect(location, tyranoAvailable, renpyAvailable, previous)
            } else {
                NativeRuntime.inspectWithStartupScript(location, tyranoAvailable, renpyAvailable, previous,
                    startupScript.toByteArray())
            }
            val inspected = response?.let { JSONObject(it).values() }
            val runtime = inspected?.get("runtime") as? String
            if (legacyTextEncoding != null && runtime != null && runtime in setOf("rfvp", "systemc", "yuris")) {
                runCatching {
                    val game = AndroidGameText.managedGame(library, path)
                    if (game.isDirectory) {
                        NativeRuntime.gameText(game.path.toByteArray(), runtime.toByteArray(),
                            "importLegacyEncoding".toByteArray(), legacyTextEncoding.toByteArray())
                    }
                }
            }
            main.post { result.success(inspected) }
        }
    }

    fun frameEnhancementCapabilities(result: MethodChannel.Result) {
        owner.post {
            val capabilities = JSONObject(NativeRuntime.frameEnhancementCapabilities()).values()
            main.post { result.success(capabilities) }
        }
    }

    fun gameRenderSettings(path: String?, scalingOnly: Boolean, result: MethodChannel.Result) {
        owner.post {
            val settings = runCatching {
                val game = AndroidGameText.managedGame(library, path).path.toByteArray()
                if (scalingOnly) NativeRuntime.gameRenderScaling(game)
                else NativeRuntime.gameRenderSettings(game)?.let { JSONObject(it).values() }
            }.getOrNull()
            main.post { result.success(settings) }
        }
    }

    fun launchFileOptions(path: String?, result: MethodChannel.Result) {
        owner.post {
            NativeRuntime.prepareMagesData(application)
            val options = NativeRuntime.launchFileOptions(path?.toByteArray(), library.absolutePath.toByteArray())
            main.post { result.success(JSONObject(options).values()) }
        }
    }

    fun readLegacyGameCards(result: MethodChannel.Result) {
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).apply {
            type = "application/json"
        }
        chooseRuntimeDocument(intent) { uri ->
            if (uri == null) {
                result.success(null)
                return@chooseRuntimeDocument
            }
            documents.execute {
                val cards = runCatching {
                    require(uri.scheme == ContentResolver.SCHEME_CONTENT)
                    val data = application.contentResolver.openInputStream(uri)?.use {
                        it.readBoundedDocument(GAME_CARDS_MAX_BYTES)
                    } ?: throw IOException()
                    NativeRuntime.parseLegacyGameCards(data)?.let { JSONArray(it).values() }
                }.getOrNull()
                main.post {
                    if (cards == null) result.error("game_cards_invalid", null, null)
                    else result.success(cards)
                }
            }
        }
    }

    fun validateLaunchFile(path: String?, selected: String?, suggestion: Boolean, portableEntry: String?,
                           result: MethodChannel.Result) {
        owner.post {
            val root = path?.toByteArray()
            val managed = library.absolutePath.toByteArray()
            val selection = if (portableEntry != null) {
                NativeRuntime.validatePortableLaunchFile(root, managed, portableEntry.toByteArray())
            } else {
                NativeRuntime.validateLaunchFile(root, managed, selected?.toByteArray(), suggestion)
            }
            main.post { result.success(JSONObject(selection).values()) }
        }
    }

    fun listLaunchFiles(path: String, directory: String?, complete: (AndroidLaunchFileBrowser.Directory?) -> Unit) {
        owner.post {
            val listing = NativeRuntime.launchFileEntries(
                path.toByteArray(), library.absolutePath.toByteArray(), directory?.toByteArray(),
            )?.let { AndroidLaunchFileBrowser.Directory(JSONObject(it)) }
            main.post { complete(listing) }
        }
    }

    fun open(path: String, selected: String?, previousRuntime: String?,
             pluginLoadMode: String?, rendering: RenderPreferences, result: MethodChannel.Result,
             startupScript: String? = null) {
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
                next.surfaceGeneration++
                owner.post {
                    if (session === next) NativeRuntime.releaseFrameSurface(next.handle)
                }
            }
        })
        owner.post {
            NativeRuntime.prepareMagesData(application)
            session = next
            next.handle = NativeRuntime.create()
            if (next.handle == 0L) {
                openFailed(next, result, "Could not create a game session.")
                return@post
            }
            val reply = try {
                val font = fontPath
                if (next.closing) {
                    openFailed(next, result, "The game session was closed.")
                    return@post
                }
                val location = path.toByteArray()
                val launchFile = selected?.toByteArray()
                val storage = application.filesDir.absolutePath.toByteArray()
                val managedLibrary = library.absolutePath.toByteArray()
                val previous = previousRuntime?.toByteArray()
                val mode = pluginLoadMode?.toByteArray()
                val enhancement = rendering.frameEnhancement?.let { JSONObject(it).toString().toByteArray() }
                val appEnhancement = rendering.appFrameEnhancement?.let { JSONObject(it).toString().toByteArray() }
                val response = if (startupScript.isNullOrEmpty()) {
                    NativeRuntime.openWithPluginLoadMode(next.handle, location, launchFile, storage, font,
                        managedLibrary, previous, mode, enhancement, appEnhancement)
                } else {
                    NativeRuntime.openWithStartupScript(next.handle, location, launchFile, storage, font,
                        managedLibrary, previous, mode, enhancement, appEnhancement, startupScript.toByteArray())
                }
                JSONObject(response)
            } catch (error: IOException) {
                openFailed(next, result, error.localizedMessage ?: "Could not read the runtime font.")
                return@post
            }
            val route = reply.optJSONObject("route")?.values()
            if (!reply.getBoolean("started")) {
                openFailed(next, result, reply.stringOrNull("message") ?: "Could not open the game.", route)
                return@post
            }
            NativeRuntime.setOutputSampling(next.handle,
                rendering.scalingOverride?.toByteArray(), rendering.defaultScaling?.toByteArray())
            NativeRuntime.setOutputResolution(next.handle,
                rendering.resolutionOverride?.toByteArray(), rendering.defaultResolution?.toByteArray())
            if (!NativeRuntime.setPaused(next.handle, !foreground)) {
                openFailed(next, result, error(next), route)
                return@post
            }
            val runtime = route?.get("runtime") as? String
            next.supportsGameTextInput = usesGameTextInput(runtime)
            next.isEntisGls = runtime == "entisgls"
            next.isMajiro = runtime == "majiro"
            next.isNexas = runtime == "nexas"
            if (runtime == "exhibit") next.exhibitGame = File(path).absolutePath
            next.isEscude = runtime == "escude"
            next.isYuris = runtime == "yuris"
            next.isCatSystem2 = runtime == "catsystem2"
            next.isArtemis = runtime == "artemis" || reply.optBoolean("usesArtemis")
            next.isKirikiri = runtime == "kirikiri" && !next.isArtemis
            val isSiglus = runtime == "siglus"
            if (next.isMajiro) {
                val game = File(path).absoluteFile
                next.majiroGame = if (game.isDirectory) game else game.parentFile
                next.majiroFiles = AndroidMajiroDocuments(application.cacheDir, majiroDocumentTransfers) {
                    main.post {
                        // An export selected in Files can finish after the game closes.
                        if (!disposed) Toast.makeText(application, R.string.majiro_file_failed, Toast.LENGTH_SHORT).show()
                    }
                }
            }
            if (runtime == "softpal") {
                val selectedPath = File(path)
                val root = if (selectedPath.isDirectory) selectedPath else selectedPath.parentFile
                if (root != null) next.softPalFiles = AndroidSoftPalDocuments(application.contentResolver, root) {
                    showRuntimeFileError(next, R.string.softpal_file_failed)
                }
            }
            if (isSiglus) next.siglusGamepad.bindings = SiglusGamepad.defaults.mapIndexed { button, default ->
                siglusBindings.getInt(button.toString(), default).takeIf { it in 0..255 } ?: default
            }
            val requiresPlatformReady = runtime == "minori" || runtime == "xsystem4" || runtime == "softpal" || runtime == "kaguya" ||
                runtime == "systemc" || runtime == "advhd" || next.isEntisGls || next.isMajiro || next.exhibitGame != null ||
                next.isEscude || next.isYuris || next.isCatSystem2 || next.isArtemis || isSiglus || runtime == "uk2" ||
                runtime == "qlie" || next.supportsGameTextInput
            next.platformReady = !requiresPlatformReady
            next.isSiglus = isSiglus
            val gameFileScaling = reply.stringOrNull("gameFileScaling")
            main.post {
                result.success(buildMap {
                    put("textureId", next.texture.id())
                    put("session", next.texture.id())
                    put("route", route)
                    put("requiresPlatformReady", requiresPlatformReady)
                    if (gameFileScaling != null) put("gameFileScaling", gameFileScaling)
                    if (runtime == "minori") put("overlayFontPath", fontPath.decodeToString())
                })
            }
            owner.post { tick(next) }
        }
    }

    fun platformReady(sessionId: Number?) {
        val playing = currentTexture ?: return
        if (sessionId?.toLong() != playing.texture.id() || playing.closing) return
        owner.post {
            playing.pendingKirikiriEnd?.let { deliver ->
                playing.pendingKirikiriEnd = null
                deliver()
                return@post
            }
            if (session !== playing || playing.platformReady) return@post
            playing.platformReady = true
            playing.exhibitGame?.let { game ->
                val mode = exhibitAspects.getString(game, null)
                if (mode != null && mode in exhibitAspectModes) {
                    sendPlatformEvent(playing, "runtimeAspectMode", mapOf("mode" to mode))
                }
            }
        }
    }

    fun softPalNameChanged(sessionId: Number?, argument: String?) {
        val playing = currentTexture ?: return
        if (playing.closing || sessionId?.toLong() != playing.texture.id() || argument == null) return
        owner.post {
            if (session === playing && playing.platformReady && playing.softPalFiles != null) {
                submitResponse(playing, "softpal_name_editor", argument)
            }
        }
    }

    fun majiroWindowCommand(sessionId: Number?, command: String?) {
        val playing = currentTexture ?: return
        if (playing.closing || sessionId?.toLong() != playing.texture.id() || command == null) return
        owner.post {
            if (playing.isMajiro && playing.platformReady && !playing.closing) {
                submitResponse(playing, "majiro_window_menu", command)
            }
        }
    }

    fun runtimeFormPreview(sessionId: Number?, selectedSlot: Number?, request: Number?) {
        val playing = currentTexture ?: return
        val slot = selectedSlot?.toLong()?.takeIf { it >= 0 } ?: return
        val requestId = request?.toLong()?.takeIf { it > 0 } ?: return
        if (playing.closing || sessionId?.toLong() != playing.texture.id()) return
        owner.post {
            val form = playing.majiroForm ?: return@post
            if (session !== playing || playing.closing || requestId <= form.previewRequestId) return@post
            if (submitResponse(playing, "runtime_form", """{"preview":$slot}""")) {
                form.previewRequestId = requestId
                form.previewSlot = slot
            }
        }
    }

    fun setForeground(active: Boolean) {
        if (active && currentTexture?.fullscreen == true) setRuntimeFullscreen(true)
        owner.post {
            foreground = active
            val playing = session ?: return@post
            if (playing.isSiglus && !active) playing.siglusGamepad.releaseAll()
            if (!NativeRuntime.setPaused(playing.handle, playing.paused || !active)) {
                finish(playing, error(playing))
            } else if (active) {
                NativeRuntime.invalidateFrame(playing.handle)
            }
        }
    }

    fun setOutputViewport(sessionId: Number?, width: Number?, height: Number?): Boolean {
        val playing = currentTexture ?: return false
        if (playing.closing || sessionId?.toLong() != playing.texture.id()) return false
        val w = width?.toLong()?.takeIf { it in 1..Int.MAX_VALUE.toLong() } ?: return false
        val h = height?.toLong()?.takeIf { it in 1..Int.MAX_VALUE.toLong() } ?: return false
        val size = (w shl 32) or h
        owner.post {
            if (session !== playing || playing.closing || size == playing.viewportSize) return@post
            playing.viewportSize = size
            NativeRuntime.setOutputViewport(playing.handle, w.toInt(), h.toInt())
        }
        return true
    }

    fun setPaused(paused: Boolean, result: MethodChannel.Result) {
        owner.post {
            val playing = session
            if (playing?.isSiglus == true && paused) playing.siglusGamepad.releaseAll()
            val changed = playing != null && NativeRuntime.setPaused(playing.handle, paused || !foreground)
            if (changed) playing.paused = paused
            val message = if (!changed && playing != null) error(playing) else "The game session is unavailable."
            main.post {
                if (changed) result.success(null) else result.error("runtime_player", message, null)
            }
        }
    }

    // Flutter's AndroidTouchProcessor converts MotionEvent.AXIS_VSCROLL to
    // physical pixels. Use the same themed FlutterActivity configuration to
    // recover the original (possibly fractional) wheel axis value.
    private fun wheelUnits(pixels: Double): Double {
        val factor = if (Build.VERSION.SDK_INT >= 26) {
            ViewConfiguration.get(context).scaledVerticalScrollFactor.toDouble()
        } else {
            // AndroidTouchProcessor caches successful pre-26 theme lookups for this view.
            if (legacyWheelFactor == 0) {
                val height = TypedValue()
                if (!context.theme.resolveAttribute(android.R.attr.listPreferredItemHeight, height, true)) {
                    return pixels / 48.0 // The embedder's fallback in physical pixels.
                }
                legacyWheelFactor = height.getDimension(context.resources.displayMetrics).toInt()
            }
            legacyWheelFactor.toDouble()
        }
        return if (factor > 0.0) pixels / factor else 0.0
    }

    fun input(values: Map<*, *>) {
        val wheel = (values["wheelPixels"] as? Number)?.let { wheelUnits(it.toDouble()) }
        owner.post {
            val playing = session ?: return@post
            fun number(key: String) = values[key] as? Number ?: 0
            val type = number("type").toInt()
            val key = number("key").toInt()
            if (playing.isSiglus && key in 1..255 && (type == KEY_DOWN || type == KEY_UP)) {
                if (type == KEY_UP || acceptsSiglusInput(playing)) playing.siglusGamepad.keyboard(key, type == KEY_DOWN)
                return@post
            }
            NativeRuntime.input(
                playing.handle, type, key,
                number("unicode").toInt(), number("x").toDouble(), number("y").toDouble(),
                number("deltaX").toDouble(), wheel ?: (values["deltaY"] as? Number ?: number("scroll")).toDouble(),
                number("button").toInt(), number("pointer").toInt(),
                number("modifiers").toInt(), values["cancelled"] == true,
            )
        }
    }

    fun xsystemModifier(values: Map<*, *>, result: MethodChannel.Result) {
        val rejected = mapOf("ok" to false)
        val playing = currentTexture
        val generation = when (val value = values["session"]) {
            is Int -> value.toLong()
            is Long -> value
            else -> null
        }
        val operation = values["operation"] as? String
        val payload = (values["payload"] ?: "") as? String
        val profile = (values["profile"] ?: "") as? String
        if (playing == null || playing.closing || generation != playing.texture.id() ||
            operation == null || payload == null || profile == null) {
            result.success(rejected)
            return
        }
        owner.post {
            val reply = if (session === playing && !playing.closing) {
                NativeRuntime.xsystemModifier(playing.handle, operation.toByteArray(), payload.toByteArray(),
                    profile.toByteArray())?.let { JSONObject(it).values() } ?: rejected
            } else rejected
            main.post {
                result.success(if (currentTexture === playing && !playing.closing) reply else rejected)
            }
        }
    }

    fun editTextInput(values: Map<*, *>, result: MethodChannel.Result) {
        fun id(key: String) = when (val value = values[key]) {
            is Int -> value.toLong()
            is Long -> value
            else -> null
        }
        val playing = currentTexture
        val sessionId = id("session")
        val revision = id("revision")
        val replaceStart = values["replaceStart"] as? Int
        val replaceEnd = values["replaceEnd"] as? Int
        val replacement = values["replacement"] as? String
        val selectionStart = values["selectionStart"] as? Int
        val selectionEnd = values["selectionEnd"] as? Int
        if (playing == null || playing.closing || sessionId != playing.texture.id() ||
            revision == null || replaceStart == null || replaceEnd == null || replacement == null ||
            selectionStart == null || selectionEnd == null) {
            result.success(null)
            return
        }
        owner.post {
            val reply = if (session === playing && playing.platformReady && playing.supportsGameTextInput && foreground &&
                !playing.paused && !playing.closing) {
                NativeRuntime.editText(
                    playing.handle, revision, replaceStart, replaceEnd, replacement.toByteArray(),
                    selectionStart, selectionEnd,
                )?.let { JSONObject(it).values() + ("session" to sessionId) }
            } else null
            main.post {
                result.success(reply.takeIf { currentTexture === playing && !playing.closing })
            }
        }
    }

    fun setSiglusControllerBlocked(sessionId: Long, blocked: Boolean) {
        val playing = currentTexture ?: return
        if (!playing.isSiglus || playing.closing || playing.texture.id() != sessionId ||
            playing.siglusFlutterFocus.blocked == blocked) return
        // MainActivity must pass events to Flutter as soon as the modal takes focus.
        playing.siglusFlutterFocus = SiglusControllerFocus(blocked)
        if (blocked) owner.post {
            if (session === playing && !playing.closing) playing.siglusGamepad.releasePhysical()
        }
    }

    fun gamepadKey(event: KeyEvent): Boolean {
        val playing = activeSiglusControllerSession() ?: return false
        val flutterFocus = playing.siglusFlutterFocus
        val nativeFocus = playing.siglusNativeFocus
        if (flutterFocus.blocked || nativeFocus.blocked) return false
        val button = siglusGamepadButton(event) ?: return false
        val device = event.deviceId
        val code = event.keyCode
        val down = event.action == KeyEvent.ACTION_DOWN
        // A button held through a modal must not become a fresh gameplay press.
        if (down && event.repeatCount > 0) return true
        owner.post {
            if (session === playing && siglusControllerReady(playing) &&
                playing.siglusFlutterFocus === flutterFocus && playing.siglusNativeFocus === nativeFocus) {
                playing.siglusGamepad.button(device, code, button, down)
            }
        }
        return true
    }

    fun gamepadMotion(event: MotionEvent): Boolean {
        val playing = activeSiglusControllerSession() ?: return false
        if (!event.isFromSource(InputDevice.SOURCE_JOYSTICK) || event.actionMasked != MotionEvent.ACTION_MOVE) {
            return false
        }
        val device = event.deviceId
        val x = event.getAxisValue(MotionEvent.AXIS_X)
        val y = event.getAxisValue(MotionEvent.AXIS_Y)
        val hatX = event.getAxisValue(MotionEvent.AXIS_HAT_X)
        val hatY = event.getAxisValue(MotionEvent.AXIS_HAT_Y)
        val flutterFocus = playing.siglusFlutterFocus
        val nativeFocus = playing.siglusNativeFocus
        val blocked = flutterFocus.blocked || nativeFocus.blocked
        owner.post {
            if (session === playing && siglusControllerReady(playing)) {
                // Observe neutral while a modal owns the controller, without sending gameplay input.
                val suppress = blocked || playing.siglusFlutterFocus !== flutterFocus ||
                    playing.siglusNativeFocus !== nativeFocus
                playing.siglusGamepad.axis(device, MotionEvent.AXIS_X, x, 13, 14, suppress)
                playing.siglusGamepad.axis(device, MotionEvent.AXIS_Y, y, 11, 12, suppress)
                playing.siglusGamepad.axis(device, MotionEvent.AXIS_HAT_X, hatX, 13, 14, suppress)
                playing.siglusGamepad.axis(device, MotionEvent.AXIS_HAT_Y, hatY, 11, 12, suppress)
            }
        }
        return !blocked
    }

    fun virtualSiglusButton(sessionId: Number?, button: Int?, down: Boolean) {
        val playing = currentTexture?.takeIf { it.isSiglus && !it.closing } ?: return
        if (sessionId?.toLong() != playing.texture.id()) return
        owner.post {
            if (session !== playing) return@post
            if (button == null) {
                playing.siglusGamepad.releaseDevice(SiglusGamepad.VIRTUAL_DEVICE)
            } else if (acceptsSiglusInput(playing)) {
                playing.siglusGamepad.button(SiglusGamepad.VIRTUAL_DEVICE, button, button, down)
            }
        }
    }

    fun releaseGamepad(device: Int? = null) {
        val playing = currentTexture?.takeIf { it.isSiglus && !it.closing } ?: return
        owner.post {
            if (session !== playing) return@post
            if (device == null) playing.siglusGamepad.releaseAll() else playing.siglusGamepad.releaseDevice(device)
        }
    }

    // Leave controller navigation with Flutter while its player controls or
    // a platform dialog own focus. The owner rechecks after queuing gameplay input.
    private fun activeSiglusControllerSession() = currentTexture?.takeIf {
        it.isSiglus && siglusControllerReady(it)
    }

    private fun siglusControllerReady(playing: Session) =
        playing.platformReady && !playing.closing && foreground && !playing.paused && !playing.siglusExporting

    private fun acceptsSiglusInput(playing: Session) =
        session === playing && siglusGameplayInputEnabled(playing)

    private fun siglusGameplayInputEnabled(playing: Session) =
        foreground && !playing.paused && !playing.siglusNativeFocus.blocked && !playing.siglusExporting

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
        currentTexture?.let {
            it.closing = true
            releaseTexture(it)
        }
        owner.post {
            session?.let(::closeNative)
        }
    }

    private fun tick(playing: Session) {
        if (session !== playing) return
        if (playing.siglusExporting) {
            owner.postDelayed({ tick(playing) }, 16)
            return
        }
        val state = NativeRuntime.tick(playing.handle)
        playing.majiroFiles?.publishCompleted()
        when (state) {
            NativeRuntime.FAILED -> finish(playing, error(playing))
            NativeRuntime.FINISHED -> finish(playing, null)
            NativeRuntime.PLAYING -> {
                if (playing.platformReady && playing.supportsGameTextInput && foreground && !playing.paused && !playing.closing) {
                    NativeRuntime.textInputChange(playing.handle)?.let {
                        sendPlatformEvent(playing, "gameTextInputState", JSONObject(it).values())
                    }
                }
                if (foreground && !playing.frameInFlight) {
                    when (val size = NativeRuntime.readFrame(playing.handle)) {
                        -1L -> finish(playing, "Could not allocate the game's video frame.")
                        0L -> Unit
                        else -> present(playing, size)
                    }
                }
                if (playing.platformReady) pollRequests(playing)
            }
        }
        if (session === playing) owner.postDelayed({ tick(playing) }, if (foreground) 16 else 100)
    }

    private fun present(playing: Session, size: Long) {
        val width = (size ushr 32).toInt()
        val height = size.toInt()
        val viewport = playing.viewportSize
        val output = NativeRuntime.outputSize(playing.handle)
        val outputWidth = (output ushr 32).toInt()
        val outputHeight = output.toInt()
        playing.frameInFlight = true
        main.post {
            val surface = if (currentTexture === playing && playing.surfaceAvailable && !playing.closing) {
                runCatching {
                    if (playing.texture.width != outputWidth || playing.texture.height != outputHeight) {
                        playing.texture.setSize(outputWidth, outputHeight)
                    }
                    playing.texture.surface
                }.getOrNull()
            } else null
            val generation = playing.surfaceGeneration
            owner.post draw@{
                if (session !== playing) return@draw
                playing.frameInFlight = false
                // The surface was obtained for the previous plan if layout changed while main was working.
                // Its cached source stays pending and the next tick selects the new geometry.
                if (surface == null || !foreground || viewport != playing.viewportSize ||
                    generation != playing.surfaceGeneration) return@draw
                val status = NativeRuntime.drawFrameStatus(playing.handle, surface)
                if (generation != playing.surfaceGeneration) return@draw
                if (status == 0) {
                    if (NativeRuntime.waitingForSurface(playing.handle)) return@draw
                    if (++playing.renderFailures >= 120) finish(playing, "Could not present the game's video frame.")
                    return@draw
                }
                playing.renderFailures = 0
                if (status >= 2 && status != playing.lastEnhancementStatus) {
                    playing.lastEnhancementStatus = status
                    sendPlatformEvent(playing, "frameEnhancementStatus",
                        mapOf("status" to if (status == 2) "active" else "fallback"))
                }
                if (size != playing.lastSize || output != playing.lastOutputSize) {
                    playing.lastSize = size
                    playing.lastOutputSize = output
                    main.post {
                        if (currentTexture === playing && !playing.closing) {
                            channel.invokeMethod("frameSize", mapOf(
                                "width" to width, "height" to height,
                                "outputWidth" to outputWidth, "outputHeight" to outputHeight,
                            ))
                        }
                    }
                }
            }
        }
    }

    private fun pollRequests(playing: Session) {
        if (session !== playing || playing.kirikiriAlertVisible) return
        repeat(16) {
            val request = NativeRuntime.pollRequest(playing.handle)?.let(::JSONObject) ?: return
            val operation = request.getString("operation")
            val argument = request.getString("argument")
            if (playing.isKirikiri && operation == "kirikiri_alert") {
                val alert = parseKirikiriAlert(argument) ?: return@repeat
                playing.kirikiriAlertVisible = true
                invokePrompt(playing, "runtimeMessage", mapOf(
                    "title" to alert.first, "message" to alert.second, "buttons" to 0,
                )) {
                    // System.inform already returned to the game. Dismissal only
                    // lets the host present the next queued notice.
                    owner.post { playing.kirikiriAlertVisible = false }
                }
                return
            }
            // EntisGLS already moved its logical cursor. Android has no
            // system warp API, so leave subsequent input absolute.
            if (playing.isEntisGls && operation == "runtime_cursor_warp") return@repeat
            // NeXAS publishes desktop window preferences while Android stays embedded.
            if (playing.isNexas && operation == "window_mode") return@repeat
            if (playing.isMajiro && handleMajiroRequest(playing, operation, argument)) return@repeat
            if (playing.exhibitGame != null && handleExhibitRequest(playing, operation, argument)) return@repeat
            if (playing.isSiglus && handleSiglusRequest(playing, operation, argument)) return@repeat
            if (playing.softPalFiles != null && handleSoftPalRequest(playing, operation, argument)) return@repeat
            if (playing.isYuris) {
                if (operation == "yuris.end") {
                    finish(playing, null)
                    return
                }
                if (handleYurisRequest(playing, operation, argument)) return@repeat
            }
            if (playing.isEscude && operation.startsWith("escude.")) {
                when (operation) {
                    "escude.dialog" -> requestEscudeDialog(playing, operation, argument)
                    "escude.caption" -> main.post {
                        if (currentTexture === playing && !playing.closing) {
                            playing.hasRuntimeCaption = true
                            setRuntimeCaption(argument)
                        }
                    }
                    "escude.shell" -> main.post {
                        if (currentTexture === playing && !playing.closing) openRuntimeUrl(argument)
                    }
                    "escude.end" -> {
                        finish(playing, null)
                        return
                    }
                }
                return@repeat
            }
            if (playing.isArtemis && handleArtemisRequest(playing, operation, argument)) return@repeat
            when (operation) {
                "dialog" -> if (playing.isCatSystem2 || playing.isArtemis) {
                    val prompt = mapOf("argument" to argument, "authoredTextButtons" to playing.isArtemis)
                    requestPrompt(playing, operation, "runtimePlatformDialog", prompt) {
                        it as? String ?: "result=0&text="
                    }
                } else {
                    requestPrompt(playing, operation, "runtimeDialog", mapOf("argument" to argument)) { reply ->
                        if (reply == true) "result=1&text=" else "result=0&text="
                    }
                }
                "runtime_popup_menu" -> {
                    val entries = runCatching { JSONArray(argument).values() }.getOrNull()
                    if (entries.isNullOrEmpty()) {
                        submitResponse(playing, operation, "")
                    } else {
                        requestPrompt(playing, operation, "runtimePopupMenu", mapOf("entries" to entries)) { reply ->
                            reply as? String ?: ""
                        }
                    }
                }
                "runtime_aspect_mode" -> sendPlatformEvent(playing, "runtimeAspectMode", mapOf("mode" to argument))
                "runtime_cursor_visible" -> showCursor(playing, argument != "visible=0")
                "runtime_form" -> requestRuntimeForm(playing, argument)
                "text_input" -> {
                    val fields = argument.split('\t', limit = 3)
                    if (fields.size != 3) {
                        submitResponse(playing, operation, "result=cancel")
                    } else {
                        val prompt = mapOf("title" to fields[0], "prompt" to fields[1], "initial" to fields[2])
                        requestPrompt(playing, operation, "textInput", prompt) { reply ->
                            (reply as? String)?.let { "result=ok\t$it" } ?: "result=cancel"
                        }
                    }
                }
                "minori_select" -> {
                    val choices = runCatching { JSONObject(argument).values() }.getOrNull()
                    if (choices == null) {
                        submitResponse(playing, operation, "index=-1")
                    } else {
                        requestPrompt(playing, operation, "choices", choices) { reply ->
                            "index=${(reply as? Number)?.toInt() ?: -1}"
                        }
                    }
                }
                "runtime_overlay" -> {
                    val overlay = runCatching { JSONObject(argument).values() }.getOrNull()
                    if (overlay != null) {
                        main.post {
                            if (currentTexture === playing && !playing.closing) {
                                channel.invokeMethod("runtimeOverlay", overlay + ("session" to playing.texture.id()))
                            }
                        }
                    }
                }
                "runtime_end" -> {
                    finish(playing, null)
                    return
                }
                // The mobile player stays embedded when the game changes desktop window mode.
                "runtime_window_mode" -> Unit
                "runtime_open_url" -> main.post {
                    if (canOpenRuntimeTarget(playing)) openRuntimeUrl(argument)
                }
                else -> {
                    finish(playing, "This runtime requested an unavailable Android service ($operation).")
                    return
                }
            }
        }
    }

    private fun handleArtemisRequest(playing: Session, operation: String, argument: String): Boolean {
        when (operation) {
            "call_native" -> submitResponse(playing, operation, "result=")
            "purchase" -> submitResponse(
                playing, operation,
                "result=-1&title=&description=&price=&token=" +
                    "&error_response=-1&error_message=In%20App%20Billing%20is%20unavailable",
            )
            "open_browser" -> main.post {
                if (currentTexture === playing && !playing.closing) openRuntimeUrl(argument)
            }
            // The script updates its status bar preference while the shell owns system bar visibility.
            "status_bar" -> Unit
            else -> return false
        }
        return true
    }

    private fun requestEscudeDialog(playing: Session, operation: String, argument: String) {
        val fields = argument.split('\t', limit = 3)
        val flags = fields.firstOrNull()?.toUIntOrNull()
        if (fields.size != 3 || flags == null) {
            submitResponse(playing, operation, "2")
            return
        }
        // Match the ACPX host's Win32 button IDs and dismissal behavior.
        val (buttons, dismissed) = when ((flags and 15u).toInt()) {
            0 -> "1:OK" to "1"
            2 -> "3:Abort|4:Retry|5:Ignore" to "2"
            3 -> "6:Yes|7:No|2:Cancel" to "2"
            4 -> "6:Yes|7:No" to "7"
            5 -> "4:Retry|2:Cancel" to "2"
            else -> "1:OK|2:Cancel" to "2"
        }
        val query = Uri.Builder()
            .appendQueryParameter("title", fields[1])
            .appendQueryParameter("message", fields[2])
            .appendQueryParameter("buttons", buttons)
            .build().encodedQuery.orEmpty()
        val ids = buttons.split('|').map { it.substringBefore(':') }
        requestPrompt(playing, operation, "runtimePlatformDialog", mapOf("argument" to query)) { reply ->
            val answer = (reply as? String)?.let { Uri.parse("?$it").getQueryParameter("result") }
            if (answer != null && answer in ids) answer else dismissed
        }
    }

    private fun handleYurisRequest(playing: Session, operation: String, argument: String): Boolean {
        when (operation) {
            "yuris.dialog" -> requestYurisDialog(playing, argument)
            "yuris.toolbar", "yuris.flash.ended" -> submitResponse(playing, operation, argument)
            "yuris.window" -> {
                val fields = argument.split('\t')
                if (fields.size >= 19 && fields[0] == "0") {
                    val caption = fields.subList(12, fields.size - 6).joinToString("\t")
                    main.post {
                        if (currentTexture !== playing || playing.closing) return@post
                        if (caption.isNotEmpty()) {
                            playing.hasRuntimeCaption = true
                            setRuntimeCaption(caption)
                        }
                        val fullscreen = fields[8] == "1"
                        if (playing.fullscreen != fullscreen) {
                            playing.fullscreen = fullscreen
                            setRuntimeFullscreen(fullscreen)
                        }
                    }
                } else if (fields.size >= 19) {
                    Log.w("AetherRuntime", "YU-RIS secondary windows are unavailable in the Android player")
                }
            }
            "open_browser" -> main.post {
                if (currentTexture === playing && !playing.closing) openRuntimeUrl(argument)
            }
            "clipboard.set" -> main.post {
                if (currentTexture === playing && !playing.closing) {
                    application.getSystemService(ClipboardManager::class.java)
                        ?.setPrimaryClip(ClipData.newPlainText("YU-RIS", argument))
                }
            }
            // These operations notify the host after the provider has applied the change.
            "yuris.save", "yuris.load", "yuris.save.data", "yuris.load.data", "yuris.menu.activate",
            "yuris.flash.pause", "yuris.flash.stop", "yuris.flash.variable", "yuris.debug_list" -> Unit
            else -> {
                if (!operation.startsWith("yuris.")) return false
                Log.w("AetherRuntime", "YU-RIS Android presentation is unavailable for $operation")
            }
        }
        return true
    }

    private fun requestYurisDialog(playing: Session, argument: String) {
        val (title, message, _, rawMode) = yurisDialogFields.matchEntire(argument)?.destructured ?: run {
            submitResponse(playing, "yuris.dialog", "result=cancel")
            return
        }
        val mode = rawMode.lowercase()
        val yesNo = mode == "yesno" || mode == "yesnocancel"
        val buttons = (if (yesNo) "1:Yes|2:No" else "1:OK") + (if (mode.endsWith("cancel")) "|3:Cancel" else "")
        val query = Uri.Builder()
            .appendQueryParameter("title", title)
            .appendQueryParameter("message", message)
            .appendQueryParameter("buttons", buttons)
            .build().encodedQuery.orEmpty()
        requestPrompt(playing, "yuris.dialog", "runtimePlatformDialog", mapOf("argument" to query)) { reply ->
            when ((reply as? String)?.let { Uri.parse("?$it").getQueryParameter("result") }) {
                "1" -> if (yesNo) "result=ok\tYES" else "result=ok\tOK"
                "2" -> if (yesNo) "result=ok\tNO" else "result=cancel"
                else -> "result=cancel"
            }
        }
    }

    private fun handleSoftPalRequest(playing: Session, operation: String, argument: String): Boolean {
        val form = Uri.parse("?$argument")
        val fields = form.queryParameterNames.associateWith { form.getQueryParameter(it).orEmpty() }
        when (operation) {
            "dialog" -> requestPrompt(playing, operation, "runtimePlatformDialog", mapOf("argument" to argument)) {
                it as? String ?: "result=0&text="
            }
            "softpal_name_editor" -> sendPlatformEvent(playing, "softPalNameEditor", mapOf("fields" to fields))
            "softpal_stand_dialog" -> requestPrompt(playing, operation, "softPalStandDialog", mapOf("fields" to fields)) {
                it as? String ?: "accepted=0"
            }
            "softpal_aspect_mode" -> argument.toIntOrNull()?.let { mode ->
                val modes = listOf("stretch", "contain", "native", "cover")
                sendPlatformEvent(playing, "runtimeAspectMode", mapOf("mode" to modes[mode.coerceIn(0, 3)]))
            }
            "softpal_cursor_visible" -> showCursor(playing, fields["visible"] != "0")
            "softpal_window_geometry" -> main.post {
                if (currentTexture === playing && !playing.closing) {
                    val reply = softPalWindowGeometry()
                    owner.post { submitResponse(playing, operation, reply) }
                }
            }
            "softpal_file_dialog" -> requestSoftPalFile(playing, fields)
            "softpal_http_get" -> {
                playing.softPalHttp?.cancel(true)
                playing.softPalHttp = documents.submit {
                    val reply = fetchSoftPalResponse(fields["url"])
                    owner.post { submitResponse(playing, operation, reply) }
                }
            }
            "softpal_open_target" -> main.post {
                if (currentTexture === playing && !playing.closing) fields["target"]?.let(openRuntimeUrl)
            }
            // SoftPal keeps its game window and pointer position inside the embedded frame.
            "softpal_window_size", "softpal_window_title", "softpal_cursor_warp" -> Unit
            else -> return false
        }
        return true
    }

    private fun requestSoftPalFile(playing: Session, fields: Map<String, String>) {
        val documents = playing.softPalFiles ?: return
        val save = fields["save"] == "1"
        val complete: (File?) -> Unit = { file ->
            val response = file?.let { "accepted=1&path=" + Uri.encode(it.absolutePath) } ?: "accepted=0&path="
            owner.post { submitResponse(playing, "softpal_file_dialog", response) }
        }
        main.post {
            if (currentTexture !== playing || playing.closing) return@post
            chooseRuntimeDocument(AndroidSoftPalDocuments.intent(fields, save)) selection@{ uri ->
                if (currentTexture !== playing || playing.closing) return@selection
                if (uri?.scheme == "content") documents.stage(uri, save, fields, complete) else complete(null)
            }
        }
    }

    private fun sendPlatformEvent(playing: Session, method: String, arguments: Map<String, Any?>) {
        main.post {
            if (currentTexture === playing && !playing.closing) {
                channel.invokeMethod(method, arguments + ("session" to playing.texture.id()))
            }
        }
    }

    private fun handleExhibitRequest(playing: Session, operation: String, argument: String): Boolean {
        when (operation) {
            "runtime_display_settings" -> requestExhibitDisplaySettings(playing)
            "runtime_screenshot_game" -> requestGameScreenshot(playing, "Screenshot.png")
            "exhibit_shortcut_file" -> when (argument) {
                "import", "export" -> chooseExhibitProfile(playing, operation, argument == "export")
                else -> submitResponse(playing, operation, "")
            }
            else -> return false
        }
        return true
    }

    private fun requestExhibitDisplaySettings(playing: Session) {
        val game = playing.exhibitGame ?: return
        invokePrompt(playing, "exhibitDisplaySettings", emptyMap()) { reply ->
            owner.post {
                if (session !== playing || playing.closing) return@post
                when {
                    reply == "shortcuts" -> submitResponse(playing, "exhibit_shortcut_editor", "")
                    reply is String && reply in exhibitAspectModes -> {
                        exhibitAspects.edit().putString(game, reply).apply()
                        sendPlatformEvent(playing, "runtimeAspectMode", mapOf("mode" to reply))
                    }
                }
            }
        }
    }

    private fun requestGameScreenshot(playing: Session, filename: String) {
        if (playing.screenshotPending || playing.closing) return
        val size = IntArray(2)
        val rgba = NativeRuntime.captureFrame(playing.handle, size)
        if (rgba == null) {
            showRuntimeFileError(playing, R.string.exhibit_screenshot_failed)
            return
        }
        playing.screenshotPending = true
        documents.execute {
            val png = framePng(size[0], size[1], rgba, opaque = true)
            main.post {
                if (currentTexture !== playing || playing.closing) return@post
                if (png == null) {
                    showRuntimeFileError(playing, R.string.exhibit_screenshot_failed)
                    owner.post { playing.screenshotPending = false }
                    return@post
                }
                val intent = Intent(Intent.ACTION_CREATE_DOCUMENT)
                    .addCategory(Intent.CATEGORY_OPENABLE)
                    .setType("image/png")
                    .putExtra(Intent.EXTRA_TITLE, filename)
                chooseRuntimeDocument(intent) { uri ->
                    owner.post selection@{
                        if (uri == null || session !== playing || playing.closing) {
                            playing.screenshotPending = false
                            return@selection
                        }
                        documents.execute {
                            if (!writeRuntimeDocument(uri) { it.write(png) }) {
                                showRuntimeFileError(playing, R.string.exhibit_screenshot_failed)
                            }
                            owner.post { playing.screenshotPending = false }
                        }
                    }
                }
            }
        }
    }

    private fun handleSiglusRequest(playing: Session, operation: String, argument: String): Boolean {
        val fields = Uri.parse("?$argument")
        when (operation) {
            // The VM has already updated its logical pointer. Android owns the system pointer.
            "siglus_mouse_warp" -> Unit
            "siglus_open_target" -> {
                val url = siglusWebTarget(fields.getQueryParameter("target")) ?: return true
                main.post { if (canOpenRuntimeTarget(playing)) openRuntimeUrl(url) }
            }
            "siglus_window_state" -> {
                val fullscreen = fields.getQueryParameter("mode")?.toIntOrNull() == 1
                val width = fields.getQueryParameter("width")?.toIntOrNull()
                val height = fields.getQueryParameter("height")?.toIntOrNull()
                main.post {
                    if (currentTexture === playing && !playing.closing) {
                        playing.fullscreen = fullscreen
                        setRuntimeFullscreen(fullscreen)
                        channel.invokeMethod("siglusWindow", mapOf(
                            "session" to playing.texture.id(), "fullscreen" to fullscreen,
                            "width" to width, "height" to height,
                        ))
                    }
                }
            }
            "siglus_cursor_visible" -> showCursor(
                playing, fields.getQueryParameter("visible") != "0",
            )
            "siglus_capture_file", "siglus_tweet", "siglus_joypad_config" -> {
                val id = fields.getQueryParameter("id")?.toULongOrNull() ?: return true
                playing.siglusNativeFocus = SiglusControllerFocus(true)
                playing.siglusGamepad.releaseAll()
                val complete = { path: String? ->
                    playing.siglusNativeFocus = SiglusControllerFocus(false)
                    submitResponse(playing, operation, "id=$id" +
                        if (path == null) "" else "&path=${Uri.encode(path)}")
                }
                when (operation) {
                    "siglus_capture_file" -> requestSiglusCapture(playing, fields, complete)
                    "siglus_tweet" -> requestSiglusShare(playing, id.toString(), fields.getQueryParameter("text").orEmpty(), complete)
                    "siglus_joypad_config" -> requestSiglusBindings(playing, complete)
                }
            }
            else -> return false
        }
        return true
    }

    private fun requestSiglusCapture(playing: Session, fields: Uri, complete: (String?) -> Boolean) {
        val save = fields.getQueryParameter("save") == "1"
        val extension = fields.getQueryParameter("extension").orEmpty()
        if (extension != "bmp" && !(save && extension == "png")) {
            complete(null)
            return
        }
        val mime = if (extension == "bmp") "image/bmp" else "image/png"
        val intent = Intent(if (save) Intent.ACTION_CREATE_DOCUMENT else Intent.ACTION_OPEN_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType(if (save) mime else "*/*")
        if (save) {
            val suggestedName = fields.getQueryParameter("path").orEmpty().replace('\\', '/')
                .substringAfterLast('/').ifBlank { "capture.$extension" }
            intent.putExtra(Intent.EXTRA_TITLE, suggestedName)
        } else {
            intent.putExtra(Intent.EXTRA_MIME_TYPES, arrayOf(mime, "image/x-ms-bmp", "application/octet-stream"))
        }
        main.post {
            if (currentTexture !== playing || playing.closing) return@post
            chooseRuntimeDocument(intent) selection@{ uri ->
                if (currentTexture !== playing || playing.closing) return@selection
                if (uri?.scheme != "content") owner.post { complete(null) }
                else documents.execute { stageSiglusCapture(playing, uri, extension, save, complete) }
            }
        }
    }

    private fun stageSiglusCapture(
        playing: Session,
        uri: Uri,
        extension: String,
        save: Boolean,
        complete: (String?) -> Boolean,
    ) {
        val resolver = application.contentResolver
        val staged = runCatching { File.createTempFile("siglus-capture-", ".$extension", application.cacheDir) }.getOrNull()
        if (staged == null) {
            owner.post { complete(null) }
            showRuntimeFileError(playing, R.string.siglus_capture_failed)
            return
        }
        val ready = if (save) staged.delete() else runCatching {
            resolver.openInputStream(uri)?.use { src ->
                staged.outputStream().use { dest ->
                    val buffer = ByteArray(64 * 1024)
                    var length = 0L
                    while (true) {
                        val bytes = src.read(buffer)
                        if (bytes < 0) break
                        length += bytes
                        if (length > SIGLUS_CAPTURE_MAX_BYTES) throw IOException("BMP is too large")
                        dest.write(buffer, 0, bytes)
                    }
                }
            } ?: throw IOException("Capture could not be opened")
        }.isSuccess
        owner.post {
            if (session !== playing) {
                staged.delete()
                return@post
            }
            val accepted = complete(if (ready) staged.absolutePath else null)
            if (!save || !accepted || !staged.isFile) {
                staged.delete()
                if (!ready || save) showRuntimeFileError(playing, R.string.siglus_capture_failed)
                return@post
            }
            // The VM encoded the capture into the staging file. Publish it
            // before the next tick can request a subsequent capture.
            playing.siglusExporting = true
            documents.execute {
                try {
                    if (!writeRuntimeDocument(uri) { dest -> staged.inputStream().use { it.copyTo(dest) } }) {
                        showRuntimeFileError(playing, R.string.siglus_capture_failed)
                    }
                } finally {
                    staged.delete()
                    owner.post { playing.siglusExporting = false }
                }
            }
        }
    }

    private fun writeRuntimeDocument(uri: Uri, write: (OutputStream) -> Unit): Boolean = try {
        uri.scheme == "content" && application.contentResolver.openOutputStream(uri, "wt")?.use(write) != null
    } catch (_: IOException) {
        false
    } catch (_: SecurityException) {
        false
    }

    fun saveSiglusSharePreview(sessionId: Number?, previewId: String?, result: MethodChannel.Result) {
        val playing = currentTexture?.takeIf { !it.closing && it.texture.id() == sessionId?.toLong() }
        val preview = playing?.siglusSharePreview?.takeIf { it.id == previewId }
        if (playing == null || preview == null) {
            result.success(false)
            return
        }
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType("image/png")
            .putExtra(Intent.EXTRA_TITLE, "capture.png")
        chooseRuntimeDocument(intent) { uri ->
            if (uri == null || currentTexture !== playing || playing.closing || playing.siglusSharePreview !== preview) {
                result.success(null)
            } else if (uri.scheme != "content") {
                result.success(false)
            } else {
                documents.execute {
                    val saved = writeRuntimeDocument(uri) { it.write(preview.png) }
                    main.post { result.success(saved) }
                }
            }
        }
    }

    private fun requestSiglusShare(playing: Session, id: String, text: String, complete: (String?) -> Boolean) {
        val size = playing.lastSize
        val frame = if (size == 0L) null else NativeRuntime.copyFrame(playing.handle)
        documents.execute {
            val preview = frame?.let { framePng((size ushr 32).toInt(), size.toInt(), it) }
            main.post {
                if (currentTexture === playing && !playing.closing) {
                    playing.siglusSharePreview = preview?.let { SiglusSharePreview(id, it) }
                }
            }
            val payload = mapOf("text" to text, "preview" to preview, "previewId" to id.takeIf { preview != null })
            invokePrompt(playing, "siglusShare", payload) { reply ->
                playing.siglusSharePreview = null
                val result = reply as? Map<*, *>
                val edited = result?.get("text") as? String
                val attachment = preview?.takeIf { result?.get("image") == true }
                if (edited == null || (edited.isBlank() && attachment == null)) {
                    owner.post { complete(null) }
                } else {
                    documents.execute {
                        val file = attachment?.let(::stageSiglusShare)
                        main.post {
                            if (currentTexture === playing && !playing.closing) {
                                if (file != null || attachment == null) shareSiglus(edited, file)
                                else showRuntimeFileError(playing, R.string.siglus_capture_failed)
                                owner.post { complete(null) }
                            } else file?.delete()
                        }
                    }
                }
            }
        }
    }

    private fun framePng(width: Int, height: Int, rgba: ByteArray, opaque: Boolean = false): ByteArray? = runCatching {
        if (width <= 0 || height <= 0 || width.toLong() * height * 4 != rgba.size.toLong()) return null
        val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        try {
            if (opaque) bitmap.setHasAlpha(false)
            bitmap.copyPixelsFromBuffer(ByteBuffer.wrap(rgba))
            ByteArrayOutputStream().use { out ->
                if (bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)) out.toByteArray() else null
            }
        } finally {
            bitmap.recycle()
        }
    }.getOrNull()

    private fun stageSiglusShare(png: ByteArray): File? {
        val directory = File(application.cacheDir, "siglus-share")
        directory.mkdirs()
        val cutoff = System.currentTimeMillis() - 24 * 60 * 60 * 1000L
        directory.listFiles()?.filter { it.lastModified() < cutoff }?.forEach { it.delete() }
        val file = runCatching { File.createTempFile("capture-", ".png", directory) }.getOrNull() ?: return null
        return if (runCatching { file.writeBytes(png) }.isSuccess) file else {
            file.delete()
            null
        }
    }

    private fun requestSiglusBindings(playing: Session, complete: (String?) -> Boolean) {
        val devices = InputDevice.getDeviceIds().asSequence().mapNotNull { id ->
            InputDevice.getDevice(id)?.takeIf {
                (it.sources and InputDevice.SOURCE_GAMEPAD) == InputDevice.SOURCE_GAMEPAD
            }?.name
        }.toList()
        invokePrompt(playing, "siglusBindings", mapOf("bindings" to playing.siglusGamepad.bindings, "devices" to devices)) { reply ->
            val values = (reply as? List<*>)?.map { it as? Int }
            owner.post {
                if (session !== playing) return@post
                if (values?.size == SiglusGamepad.BUTTON_COUNT && values.all { it != null && it in 0..255 }) {
                    val bindings = values.filterNotNull()
                    playing.siglusGamepad.bindings = bindings
                    val edit = siglusBindings.edit()
                    bindings.forEachIndexed { button, vk -> edit.putInt(button.toString(), vk) }
                    edit.apply()
                }
                complete(null)
            }
        }
    }

    private fun chooseExhibitProfile(playing: Session, operation: String, export: Boolean) {
        main.post {
            if (currentTexture !== playing || playing.closing) return@post
            val intent = Intent(if (export) Intent.ACTION_CREATE_DOCUMENT else Intent.ACTION_OPEN_DOCUMENT)
                .addCategory(Intent.CATEGORY_OPENABLE)
                .setType(if (export) "application/octet-stream" else "*/*")
            if (export) intent.putExtra(Intent.EXTRA_TITLE, "shortcut.rnf")
            chooseRuntimeDocument(intent) selection@{ uri ->
                if (currentTexture !== playing || playing.closing) return@selection
                if (uri == null) {
                    owner.post { submitResponse(playing, operation, "") }
                } else {
                    documents.execute { stageExhibitProfile(playing, operation, export, uri) }
                }
            }
        }
    }

    private fun stageExhibitProfile(playing: Session, operation: String, export: Boolean, uri: Uri) {
        val resolver = application.contentResolver
        val failureMessage = if (export) R.string.exhibit_profile_export_failed
            else R.string.exhibit_profile_import_failed
        val profile = runCatching {
            File.createTempFile("exhibit-", ".rnf", application.cacheDir)
        }.getOrNull()
        if (profile == null) {
            owner.post { submitResponse(playing, operation, "") }
            showRuntimeFileError(playing, failureMessage)
            return
        }
        val ready = if (export) profile.delete() else runCatching {
            resolver.openInputStream(uri)?.use { input ->
                val bytes = input.readBoundedDocument(EXHIBIT_PROFILE_MAX_BYTES)
                profile.writeBytes(bytes)
            } ?: throw IOException()
        }.isSuccess
        owner.post {
            if (session !== playing) {
                profile.delete()
                return@post
            }
            val accepted = submitResponse(playing, operation, if (ready) profile.absolutePath else "")
            if (!export || !accepted || !profile.isFile) {
                profile.delete()
                if (!ready) showRuntimeFileError(playing, failureMessage)
                return@post
            }
            documents.execute {
                try {
                    resolver.openOutputStream(uri, "wt")?.use { output ->
                        profile.inputStream().use { it.copyTo(output) }
                    } ?: throw IOException()
                } catch (_: IOException) {
                    showRuntimeFileError(playing, failureMessage)
                } catch (_: SecurityException) {
                    showRuntimeFileError(playing, failureMessage)
                } finally {
                    profile.delete()
                }
            }
        }
    }

    private fun showRuntimeFileError(playing: Session, message: Int) {
        main.post {
            if (currentTexture === playing && !playing.closing) {
                Toast.makeText(application, message, Toast.LENGTH_SHORT).show()
            }
        }
    }

    private fun handleMajiroRequest(playing: Session, operation: String, argument: String): Boolean {
        when (operation) {
            "majiro_message" -> {
                val message = runCatching { JSONObject(argument) }.getOrNull()
                if (message == null) {
                    submitResponse(playing, operation, "0")
                } else {
                    val prompt = mapOf(
                        "title" to message.optString("title"),
                        "message" to message.optString("message"),
                        "buttons" to (message.optInt("style") and 15),
                    )
                    requestPrompt(playing, operation, "runtimeMessage", prompt) { reply ->
                        if (reply == true) "1" else "0"
                    }
                }
            }
            "runtime_form" -> requestMajiroForm(playing, argument)
            "majiro_save_preview" -> publishMajiroPreview(playing, argument)
            "majiro_window_menu" -> sendPlatformEvent(playing, "majiroWindowMenu", mapOf("argument" to argument))
            "majiro_capture_picture" -> requestGameScreenshot(playing, "capture.png")
            "majiro_open_manual" -> requestMajiroManual(playing, argument)
            // These notifications do not wait for a reply.
            "runtime_window_on_top", "runtime_cursor_warp", "majiro_cursor_image" -> Unit
            else -> {
                val request = AndroidMajiroDocuments.Request.entries.firstOrNull { it.operation == operation }
                    ?: return false
                requestMajiroDocument(playing, request, argument)
            }
        }
        return true
    }

    private fun canOpenRuntimeTarget(playing: Session) =
        currentTexture === playing && !playing.closing && !playing.nativeClosed

    private fun requestMajiroManual(playing: Session, argument: String) {
        val game = playing.majiroGame ?: return
        documents.execute {
            if (playing.closing || playing.nativeClosed) return@execute
            val staged = AndroidMajiroManual.stage(application.cacheDir, game, argument) ?: return@execute
            main.post {
                if (!canOpenRuntimeTarget(playing) || !openMajiroManual(staged)) {
                    documents.execute(staged::discard)
                }
            }
        }
    }

    private fun requestMajiroDocument(playing: Session, request: AndroidMajiroDocuments.Request, suggestion: String) {
        val files = playing.majiroFiles ?: return
        files.nextRequest()
        main.post {
            if (currentTexture !== playing || playing.closing) return@post
            val load = request == AndroidMajiroDocuments.Request.LOAD
            val intent = Intent(if (load) Intent.ACTION_OPEN_DOCUMENT else Intent.ACTION_CREATE_DOCUMENT)
                .addCategory(Intent.CATEGORY_OPENABLE)
                .setType(request.mime)
            if (!load) intent.putExtra(Intent.EXTRA_TITLE, request.title(suggestion))
            chooseRuntimeDocument(intent) selection@{ uri ->
                if (currentTexture !== playing || playing.closing) return@selection
                if (uri == null || uri.scheme != ContentResolver.SCHEME_CONTENT) {
                    owner.post { if (!playing.closing) submitResponse(playing, request.operation, "") }
                    if (uri != null) showRuntimeFileError(playing, R.string.majiro_file_failed)
                    return@selection
                }
                val resolver = application.contentResolver
                files.stage(
                    request, { resolver.openInputStream(uri) }, { resolver.openOutputStream(uri, "wt") },
                ) { staged ->
                    owner.post stageReady@{
                        if (session !== playing || playing.closing) {
                            staged?.let(files::discard)
                            return@stageReady
                        }
                        val accepted = submitResponse(playing, request.operation, staged?.file?.absolutePath.orEmpty())
                        if (staged != null && accepted) {
                            files.retain(staged)
                        } else {
                            staged?.let(files::discard)
                            showRuntimeFileError(playing, R.string.majiro_file_failed)
                        }
                    }
                }
            }
        }
    }

    private fun showCursor(playing: Session, visible: Boolean) {
        main.post {
            if (currentTexture === playing && !playing.closing) {
                channel.invokeMethod("cursorVisibility", mapOf(
                    "session" to playing.texture.id(), "visible" to visible,
                ))
            }
        }
    }

    private fun requestMajiroForm(playing: Session, argument: String) {
        val form = MajiroForm()
        playing.majiroForm = form
        invokePrompt(playing, "runtimeForm", mapOf("argument" to argument)) { reply ->
            owner.post {
                if (session === playing && !playing.closing && playing.majiroForm === form) {
                    playing.majiroForm = null
                    val response = reply as? String ?: """{"result":"2","values":{}}"""
                    submitResponse(playing, "runtime_form", response)
                }
            }
        }
    }

    private fun publishMajiroPreview(playing: Session, argument: String) {
        val form = playing.majiroForm ?: return
        val preview = runCatching { JSONObject(argument) }.getOrNull() ?: return
        val slot = form.previewSlot ?: return
        if (preview.optLong("slot", -1) != slot) return
        form.previewSlot = null
        sendPlatformEvent(playing, "runtimeFormPreview", mapOf(
            "slot" to slot, "requestId" to form.previewRequestId, "png" to preview.stringOrNull("png"),
        ))
    }

    private fun requestRuntimeForm(playing: Session, argument: String) {
        requestPrompt(playing, "runtime_form", "runtimeForm", mapOf("argument" to argument)) { reply ->
            reply as? String ?: """{"result":"2","values":{}}"""
        }
    }

    private fun requestPrompt(
        playing: Session,
        operation: String,
        method: String,
        arguments: Map<String, Any?>,
        response: (Any?) -> String,
    ) {
        invokePrompt(playing, method, arguments) { reply ->
            owner.post { submitResponse(playing, operation, response(reply)) }
        }
    }

    private fun invokePrompt(
        playing: Session,
        method: String,
        arguments: Map<String, Any?>,
        reply: (Any?) -> Unit,
    ) {
        main.post {
            if (currentTexture !== playing || playing.closing) return@post
            val payload = arguments + ("session" to playing.texture.id())
            channel.invokeMethod(method, payload, object : MethodChannel.Result {
                override fun success(result: Any?) = respond(result)
                override fun error(code: String, message: String?, details: Any?) = respond(null)
                override fun notImplemented() = respond(null)

                private fun respond(value: Any?) {
                    if (currentTexture === playing && !playing.closing) reply(value)
                }
            })
        }
    }

    private fun submitResponse(playing: Session, operation: String, response: String): Boolean =
        session === playing &&
            NativeRuntime.submitResponse(playing.handle, operation.toByteArray(), response.toByteArray())

    private fun drainKirikiriAlerts(playing: Session): List<Map<String, String>> = buildList {
        while (playing.handle != 0L) {
            val request = NativeRuntime.pollRequest(playing.handle)?.let(::JSONObject) ?: break
            if (request.getString("operation") != "kirikiri_alert") break
            val (title, message) = parseKirikiriAlert(request.getString("argument")) ?: continue
            add(mapOf("title" to title, "message" to message))
        }
    }

    private fun openFailed(
        next: Session, result: MethodChannel.Result, message: String, route: Map<String, Any?>? = null,
    ) {
        val alerts = if (route?.get("runtime") == "kirikiri" && !next.closing) {
            drainKirikiriAlerts(next)
        } else emptyList()
        closeNative(next)
        main.post {
            releaseTexture(next)
            result.error("runtime_player", message, kirikiriLaunchErrorDetails(route, alerts))
        }
    }

    private fun finish(playing: Session, message: String?) {
        if (session !== playing) return
        val alerts = if (playing.isKirikiri && !playing.closing) drainKirikiriAlerts(playing) else emptyList()
        val arguments = kirikiriEndedArguments(playing.texture.id(), message, alerts, playing.kirikiriAlertVisible)
        closeNative(playing)
        fun deliver() {
            main.post {
                if (currentTexture !== playing) return@post
                releaseTexture(playing)
                if (!disposed && !playing.closing) channel.invokeMethod("ended", arguments)
            }
        }
        // The first owner-thread tick may end the VM before Flutter has received
        // its session ID. Only the delivery waits for ready, the handle is gone.
        if (playing.isKirikiri && !playing.platformReady) playing.pendingKirikiriEnd = ::deliver else deliver()
    }

    private fun closeNative(playing: Session) {
        playing.pendingKirikiriEnd = null
        if (session !== playing) return
        playing.nativeClosed = true
        if (playing.isSiglus && playing.handle != 0L) playing.siglusGamepad.releaseAll()
        session = null
        playing.softPalHttp?.cancel(true)
        if (playing.handle != 0L) NativeRuntime.destroy(playing.handle)
        playing.majiroFiles?.close()
        playing.softPalFiles?.close()
        playing.handle = 0L
    }

    private fun releaseTexture(playing: Session) {
        if (currentTexture !== playing) return
        if (playing.fullscreen) setRuntimeFullscreen(false)
        if (playing.hasRuntimeCaption) setRuntimeCaption(null)
        currentTexture = null
        playing.texture.setCallback(null)
        playing.texture.release()
    }

    private fun error(playing: Session): String = JSONObject(NativeRuntime.error(playing.handle))
        .stringOrNull("message") ?: "The game session could not continue."
}

private fun JSONObject.stringOrNull(key: String): String? = if (isNull(key)) null else getString(key)

internal fun kirikiriLaunchErrorDetails(
    route: Map<String, Any?>?, alerts: List<Map<String, String>>,
): Map<String, Any?>? = if (alerts.isEmpty()) route else route.orEmpty() + ("kirikiriAlerts" to alerts)

internal fun kirikiriEndedArguments(
    session: Long, message: String?, alerts: List<Map<String, String>>, keepAlert: Boolean,
): Any? {
    if (alerts.isEmpty() && !keepAlert) return message
    return buildMap {
        put("session", session)
        put("message", message)
        put("kirikiriAlerts", alerts)
        if (keepAlert) put("keepKirikiriAlert", true)
    }
}

internal fun parseKirikiriAlert(argument: String): Pair<String, String>? {
    val content = argument.trim { it <= ' ' }
    val separator = content.indexOf(" | ")
    if (separator < 0) return null
    val message = content.substring(separator + 3).trim { it <= ' ' }
    if (message.isEmpty()) return null
    return content.substring(0, separator).trim { it <= ' ' } to message
}

internal fun usesGameTextInput(runtime: String?): Boolean = when (runtime) {
    "kirikiri", "avg32", "reallive", "nexas" -> true
    else -> false
}

internal fun JSONObject.values(): Map<String, Any?> = keys().asSequence().associateWith { jsonValue(get(it)) }

private fun JSONArray.values(): List<Any?> = (0 until length()).map { jsonValue(get(it)) }

private fun jsonValue(value: Any): Any? = when (value) {
    JSONObject.NULL -> null
    is JSONObject -> value.values()
    is JSONArray -> value.values()
    else -> value
}

internal fun InputStream.readBoundedDocument(limit: Int): ByteArray {
    val buffer = ByteArray(limit + 1)
    var length = 0
    while (length < buffer.size) {
        val count = read(buffer, length, buffer.size - length)
        if (count < 0) return buffer.copyOf(length)
        if (count == 0) throw IOException("No data from document provider")
        length += count
    }
    throw IOException("Document exceeds its size limit")
}
