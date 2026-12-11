package org.github.krkr2.aether.flutter.preview

import android.content.Context
import android.util.Log
import android.view.Surface

internal object NativeRuntime {
    const val PLAYING = 2
    const val FAILED = 3
    const val FINISHED = 4

    private val loaded: Boolean by lazy {
        try {
            // Load explicitly so its existing JNI_OnLoad records the JavaVM.
            System.loadLibrary("engine_api")
            System.loadLibrary("aether_flutter_android")
            true
        } catch (error: LinkageError) {
            Log.e("AetherRuntime", "Could not load the Android runtime host", error)
            false
        }
    }

    fun install(context: Context): Boolean {
        if (loaded) initialize(context.applicationContext)
        return loaded
    }

    private external fun initialize(context: Context)
    private external fun magesDataLinked(): Boolean
    private external fun registerMagesWithData(path: ByteArray): Boolean
    private val magesData = MagesDataPreparation()

    // The playback owner thread retries an incomplete install on later operations.
    fun prepareMagesData(context: Context) {
        try {
            magesData.prepare(::magesDataLinked) {
                registerMagesWithData(runtimeMagesData(context).absolutePath.toByteArray())
            }
        } catch (error: java.io.IOException) {
            Log.e("AetherMages", "Could not install MAGES runtime assets", error)
        }
    }

    external fun providers(): String
    external fun gameRenderScaling(game: ByteArray): String?
    external fun frameEnhancementCapabilities(): String
    external fun gameRenderSettings(game: ByteArray): String?
    external fun gameText(game: ByteArray, runtime: ByteArray, method: ByteArray, value: ByteArray): String
    external fun gameTextInLibrary(game: ByteArray, runtime: ByteArray, method: ByteArray, value: ByteArray,
                                   storage: ByteArray): String
    external fun xsystemModsAvailable(game: ByteArray, runtime: ByteArray): Boolean
    external fun runXsystemMods(game: ByteArray, runtime: ByteArray, operation: ByteArray, argument: ByteArray): String
    external fun saveArchivesLinked(): Boolean
    external fun createArchiveJob(): Long
    external fun destroyArchiveJob(handle: Long)
    external fun archiveJobProgress(handle: Long): Int
    external fun cancelArchiveJob(handle: Long)
    external fun runArchiveJob(handle: Long, path: ByteArray, destination: ByteArray?, password: ByteArray): String?
    external fun runArchiveJobTo(
        handle: Long, path: ByteArray, destination: ByteArray, password: ByteArray, layout: ByteArray, conflict: ByteArray,
    ): String?
    external fun saveExchange(
        game: ByteArray, storage: ByteArray, library: ByteArray, title: ByteArray, runtime: ByteArray,
        launch: ByteArray?, archive: ByteArray, backup: ByteArray?,
    ): String
    external fun recoverLegacyMinoriSaves(game: ByteArray, legacyRoot: ByteArray): String
    external fun flashPlaybackLinked(): Boolean
    external fun flashCatalog(root: ByteArray, relative: ByteArray, query: Int): String?
    external fun inspect(path: ByteArray, tyranoAvailable: Boolean, renpyAvailable: Boolean,
                         previousRuntime: ByteArray?): String?
    external fun inspectWithStartupScript(path: ByteArray, tyranoAvailable: Boolean, renpyAvailable: Boolean,
                                          previousRuntime: ByteArray?, startupScript: ByteArray): String?
    external fun launchFileOptions(path: ByteArray?, library: ByteArray): String
    external fun parseLegacyGameCards(data: ByteArray): String?
    external fun validatePortableLaunchFile(path: ByteArray?, library: ByteArray, relative: ByteArray): String
    external fun validateLaunchFile(path: ByteArray?, library: ByteArray, selected: ByteArray?,
                                    suggestion: Boolean): String
    external fun launchFileEntries(path: ByteArray, library: ByteArray, directory: ByteArray?): String?
    external fun prepareRenpy(path: ByteArray, storage: ByteArray, library: ByteArray): String
    external fun createTyranoJob(): Long
    external fun cancelTyranoJob(handle: Long)
    external fun tyranoJobProgress(handle: Long): Int
    external fun destroyTyranoJob(handle: Long)
    external fun prepareTyrano(handle: Long, path: ByteArray, storage: ByteArray, library: ByteArray): String
    external fun manageCache(storage: ByteArray, path: ByteArray?, library: ByteArray, clear: Boolean): Long
    external fun create(): Long
    external fun destroy(handle: Long)
    external fun open(handle: Long, path: ByteArray, selected: ByteArray?, storage: ByteArray,
                      font: ByteArray, library: ByteArray, previousRuntime: ByteArray?): String
    external fun openWithEnhancement(
        handle: Long,
        path: ByteArray,
        selected: ByteArray?,
        storage: ByteArray,
        font: ByteArray,
        library: ByteArray,
        previousRuntime: ByteArray?,
        frameEnhancement: ByteArray?,
        appFrameEnhancement: ByteArray?,
    ): String
    external fun openWithPluginLoadMode(
        handle: Long,
        path: ByteArray,
        selected: ByteArray?,
        storage: ByteArray,
        font: ByteArray,
        library: ByteArray,
        previousRuntime: ByteArray?,
        pluginLoadMode: ByteArray?,
        frameEnhancement: ByteArray?,
        appFrameEnhancement: ByteArray?,
    ): String
    external fun openWithStartupScript(
        handle: Long,
        path: ByteArray,
        selected: ByteArray?,
        storage: ByteArray,
        font: ByteArray,
        library: ByteArray,
        previousRuntime: ByteArray?,
        pluginLoadMode: ByteArray?,
        frameEnhancement: ByteArray?,
        appFrameEnhancement: ByteArray?,
        startupScript: ByteArray,
    ): String

    external fun setOutputSampling(handle: Long, scalingOverride: ByteArray?, defaultScaling: ByteArray?)
    external fun setOutputResolution(handle: Long, resolutionOverride: ByteArray?, defaultResolution: ByteArray?)

    external fun setOutputViewport(handle: Long, width: Int, height: Int)

    external fun tick(handle: Long): Int
    external fun error(handle: Long): String
    external fun setPaused(handle: Long, paused: Boolean): Boolean
    external fun input(
        handle: Long,
        type: Int,
        key: Int,
        unicode: Int,
        x: Double,
        y: Double,
        deltaX: Double,
        deltaY: Double,
        button: Int,
        pointer: Int,
        modifiers: Int,
        cancelled: Boolean,
    )

    external fun textInputChange(handle: Long): String?
    external fun xsystemModifier(handle: Long, operation: ByteArray, payload: ByteArray, profile: ByteArray): String?
    external fun editText(
        handle: Long, revision: Long, replaceStart: Int, replaceEnd: Int,
        replacement: ByteArray, selectionStart: Int, selectionEnd: Int,
    ): String?

    external fun pollRequest(handle: Long): String?
    external fun submitResponse(handle: Long, operation: ByteArray, argument: ByteArray): Boolean
    external fun siglusKey(handle: Long, key: Int, pressed: Boolean)
    external fun copyFrame(handle: Long): ByteArray?
    external fun captureFrame(handle: Long, size: IntArray): ByteArray?
    external fun readFrame(handle: Long): Long
    external fun outputSize(handle: Long): Long
    external fun invalidateFrame(handle: Long)
    external fun releaseFrameSurface(handle: Long)
    external fun drawFrameStatus(handle: Long, surface: Surface): Int
    external fun drawFrame(handle: Long, surface: Surface): Boolean
    external fun waitingForSurface(handle: Long): Boolean
}

internal class MagesDataPreparation {
    private var ready = false

    fun prepare(linked: () -> Boolean, register: () -> Boolean) {
        if (!ready) ready = !linked() || register()
    }
}
