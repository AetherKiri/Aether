package org.github.krkr2.aether.flutter.preview

import android.app.Activity
import android.content.ContentResolver
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.util.Log
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

internal class AndroidXSystemMods(
    private val activity: Activity,
    private val library: File,
    private val chooseDocument: (Intent, (Uri?) -> Unit) -> Unit,
    private val playbackBusy: () -> Boolean,
) {
    companion object {
        private val worker = Executors.newSingleThreadExecutor { Thread(it, "AetherXSystemMods") }
        private val processing = AtomicBoolean()
        val gameBusy: Boolean get() = processing.get()
    }

    private val application = activity.applicationContext
    private var selecting = false
    private var detached = false

    fun available(path: String?, runtime: String?, result: MethodChannel.Result) {
        worker.execute {
            val supported = runCatching {
                val game = resolveGame(path)
                NativeRuntime.xsystemModsAvailable(game.path.toByteArray(), runtime.orEmpty().toByteArray())
            }.getOrDefault(false)
            activity.runOnUiThread { if (!detached) result.success(supported) }
        }
    }

    fun manage(path: String?, runtime: String?, operation: String?, modId: String?, result: MethodChannel.Result) {
        if (operation != "list" && operation != "uninstall") {
            result.error("invalid_operation", null, null)
            return
        }
        run(result) {
            val game = resolveGame(path)
            nativeResult(game, runtime, operation, modId.orEmpty())
        }
    }

    fun choose(path: String?, runtime: String?, folder: Boolean, result: MethodChannel.Result) {
        if (selecting || gameBusy || playbackBusy()) {
            result.error("mod_busy", null, null)
            return
        }
        val intent = if (folder) {
            Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PREFIX_URI_PERMISSION)
        } else {
            Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
                .setType("*/*").addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        selecting = true
        chooseDocument(intent) { uri ->
            selecting = false
            if (detached) return@chooseDocument
            if (uri == null) {
                result.success(null)
                return@chooseDocument
            }
            run(result) {
                val game = resolveGame(path)
                val staging = File(application.cacheDir, "xsystem-mod-${UUID.randomUUID()}")
                if (!staging.mkdir()) throw ModFailure("io_failed")
                try {
                    val source = try {
                        stageSource(uri, folder, staging)
                    } catch (error: Exception) {
                        Log.w("AetherXSystemMods", "Could not read the selected MOD source", error)
                        throw ModFailure("invalid_source")
                    }
                    nativeResult(game, runtime, "install", source.path)
                } finally {
                    staging.deleteRecursively()
                }
            }
        }
    }

    fun detach() { detached = true }

    private fun run(result: MethodChannel.Result, operation: () -> Map<String, Any?>) {
        if (selecting || playbackBusy() || !processing.compareAndSet(false, true)) {
            result.error("mod_busy", null, null)
            return
        }
        worker.execute {
            val reply = runCatching(operation)
            activity.runOnUiThread {
                processing.set(false)
                if (!detached) {
                    reply.onSuccess(result::success).onFailure { error ->
                        result.error((error as? ModFailure)?.code ?: "io_failed", null, null)
                    }
                }
            }
        }
    }

    private fun resolveGame(path: String?): File {
        val entry = try {
            AndroidGameText.managedGame(library, path)
        } catch (_: IOException) {
            throw ModFailure("invalid_game")
        }
        return if (entry.isDirectory) entry else entry.parentFile ?: throw ModFailure("invalid_game")
    }

    private fun stageSource(uri: Uri, folder: Boolean, staging: File): File {
        val resolver = application.contentResolver
        if (uri.scheme != ContentResolver.SCHEME_CONTENT) throw IOException("Expected a selected MOD")
        val document = if (folder) {
            if (!DocumentsContract.isTreeUri(uri)) throw IOException("Expected a selected MOD folder")
            DocumentsContract.buildDocumentUriUsingTree(uri, DocumentsContract.getTreeDocumentId(uri))
        } else uri
        val name = resolver.query(document, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { if (it.moveToFirst()) it.getString(0) else null }
            ?.takeIf(::validDocumentName) ?: throw IOException("Cannot read the selected MOD name")
        val source = File(staging, name)
        if (folder) {
            if (!source.mkdir()) throw IOException("Cannot stage MOD folder")
            copyDocumentTree(uri, resolver, source)
        } else {
            val stream = resolver.openInputStream(document) ?: throw IOException("Cannot open MOD file")
            stream.use { input -> source.outputStream().buffered().use { output -> input.copyTo(output) } }
        }
        return source
    }

    private fun nativeResult(game: File, runtime: String?, operation: String, argument: String): Map<String, Any?> =
        JSONObject(NativeRuntime.runXsystemMods(
            game.path.toByteArray(), runtime.orEmpty().toByteArray(), operation.toByteArray(), argument.toByteArray(),
        )).values()

    private class ModFailure(val code: String) : IOException(code)
}
