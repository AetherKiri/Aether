package org.github.krkr2.aether.flutter.preview

import android.content.ContentResolver
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.util.UUID
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

internal class AndroidSaveArchives(
    context: Context,
    private val library: File,
    private val chooseDocument: (Intent, (Uri?) -> Unit) -> Unit,
    private val playbackActive: () -> Boolean,
) {
    companion object {
        private const val MIME = "application/zip"
        private const val ARCHIVE_NAME = "Aether Saves.zip"
        // Match the shared ZIP reader's maximum input size.
        private const val MAX_ARCHIVE_SIZE = 1024L * 1024 * 1024
        private val gameTransfer = AtomicBoolean()
        val gameBusy: Boolean get() = gameTransfer.get()
    }

    private val resolver = context.contentResolver
    private val storage = context.filesDir.canonicalFile
    private val cache = context.cacheDir.canonicalFile
    private val exports = File(cache, "save-exports")
    private val backups = File(storage, "save-backups")
    private val previous = context.getSharedPreferences("aether_previous_save_backups", Context.MODE_PRIVATE)
    private val worker = Executors.newSingleThreadExecutor { Thread(it, "AetherSaveExchange") }
    private val main = Handler(Looper.getMainLooper())
    private val transient = mutableSetOf<String>() // Worker-owned cache entries.
    private var selection: Uri? = null
    @Volatile private var detached = false

    private class Failure(val code: String, val details: Any? = null) : IOException(code)

    fun choose(result: MethodChannel.Result) {
        selection = null
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType("*/*")
            .putExtra(Intent.EXTRA_MIME_TYPES, arrayOf(MIME, "application/x-zip-compressed", "application/octet-stream"))
        chooseDocument(intent) { uri ->
            if (detached) return@chooseDocument
            selection = uri?.takeIf { it.scheme == ContentResolver.SCHEME_CONTENT }
            result.success(selection?.let { mapOf("path" to it.toString()) })
        }
    }

    fun present(id: String?, previous: Boolean, result: MethodChannel.Result) {
        val source = runCatching { archiveFile(if (previous) backups else exports, id) }.getOrNull()
        if (source == null || !source.isFile) {
            result.error("save_file_access", null, null)
            return
        }
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT)
            .addCategory(Intent.CATEGORY_OPENABLE)
            .setType(MIME)
            .putExtra(Intent.EXTRA_TITLE, ARCHIVE_NAME)
        chooseDocument(intent) { uri ->
            if (detached) return@chooseDocument
            if (uri == null) {
                result.success(false)
                return@chooseDocument
            }
            run(result, ioError = "write_failed") {
                if (uri.scheme != ContentResolver.SCHEME_CONTENT) throw Failure("save_file_access")
                resolver.openOutputStream(uri, "wt")?.use { output ->
                    source.inputStream().use { input -> input.copyTo(output) }
                } ?: throw Failure("write_failed")
                true
            }
        }
    }

    fun exchange(arguments: Map<*, *>, restore: Boolean, result: MethodChannel.Result) {
        val selected = selection
        if (restore) selection = null
        run(result, useGame = true) {
            val game = resolveGame(arguments["path"] as? String)
            val title = arguments["title"] as? String ?: throw Failure("save_location_unavailable")
            val runtime = arguments["runtime"] as? String ?: throw Failure("save_location_unavailable")
            val launch = arguments["launchFile"] as? String
            val id = UUID.randomUUID().toString()
            val output = archiveFile(if (restore) backups else exports, id) ?: throw Failure("write_failed")
            val report = if (restore) {
                val input = arguments["archivePath"] as? String ?: throw Failure("save_file_access")
                readArchive(input, selected) { source -> exchange(game, title, runtime, launch, source, output) }
            } else {
                transient.add(id)
                exchange(game, title, runtime, launch, output, null)
            }
            val backedUp = restore && report.optBoolean("backedUp")
            val failure = report.optString("error", "save_file_access")
            if (backedUp && !previous.edit().putString(backupKey(game), id).commit()) {
                Log.w("AetherSaveExchange", "Could not persist the latest backup ID")
            }
            if ((restore && !backedUp) || (!restore && failure.isNotEmpty())) {
                output.parentFile?.deleteRecursively()
                transient.remove(id)
            }
            if (failure.isNotEmpty()) throw Failure(failure, if (backedUp) mapOf("archiveId" to id) else null)
            buildMap<String, Any> {
                put("count", report.optInt("count"))
                put("bytes", report.optLong("bytes"))
                put("backedUp", backedUp)
                if (!restore || backedUp) {
                    put("archiveId", id)
                    put("archivePath", output.path)
                }
            }
        }
    }

    fun recoverMinori(arguments: Map<*, *>, result: MethodChannel.Result) {
        val path = arguments["path"] as? String
        if (arguments["runtime"] != "minori" || path.isNullOrEmpty()) {
            result.error("unsafe_path", null, null)
            return
        }
        if (playbackActive() || gameBusy) {
            result.error("save_busy", null, null)
            return
        }
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PREFIX_URI_PERMISSION)
        chooseDocument(intent) { tree ->
            if (detached) return@chooseDocument
            if (tree == null) {
                result.success(null)
                return@chooseDocument
            }
            run(result, useGame = true, ioError = "write_failed") {
                val game = resolveGame(path)
                if (!game.isDirectory) throw Failure("game_directory_missing")
                try {
                    AndroidMinoriLegacy.withSource(resolver, tree, cache, { detached }) { source ->
                        val report = JSONObject(NativeRuntime.recoverLegacyMinoriSaves(
                            game.path.toByteArray(), source.path.toByteArray(),
                        ))
                        mapOf("error" to report.optString("error", "write_failed"), "count" to report.optInt("count"))
                    }
                } catch (_: AndroidMinoriLegacy.InvalidSource) {
                    throw Failure("unsafe_path")
                } catch (_: SecurityException) {
                    throw Failure("unsafe_path")
                }
            }
        }
    }

    fun previousBackup(path: String?, result: MethodChannel.Result) {
        run(result) {
            val game = resolveGame(path)
            val id = previous.getString(backupKey(game), null)
            id?.takeIf { archiveFile(backups, it)?.isFile == true }
        }
    }

    fun discard(id: String?, result: MethodChannel.Result) {
        run(result) {
            archiveFile(exports, id)?.parentFile?.deleteRecursively()
            if (id != null) transient.remove(id)
            null
        }
    }

    fun detach() {
        detached = true
        selection = null
        worker.execute {
            transient.forEach { archiveFile(exports, it)?.parentFile?.deleteRecursively() }
            transient.clear()
        }
        worker.shutdown()
    }

    private fun exchange(game: File, title: String, runtime: String, launch: String?, input: File, backup: File?) =
        JSONObject(NativeRuntime.saveExchange(
            game.path.toByteArray(), storage.path.toByteArray(), library.path.toByteArray(),
            title.toByteArray(), runtime.toByteArray(), launch?.toByteArray(), input.path.toByteArray(),
            backup?.path?.toByteArray(),
        ))

    private fun resolveGame(path: String?): File {
        if (path == null) throw Failure("save_location_unavailable")
        return try {
            AndroidGameText.managedGame(library, path)
        } catch (_: IOException) {
            throw Failure("game_directory_missing")
        }
    }

    private fun backupKey(game: File) = game.relativeTo(library.canonicalFile).invariantSeparatorsPath

    private fun archiveFile(root: File, id: String?): File? {
        if (id == null) return null
        val uuid = runCatching { UUID.fromString(id) }.getOrNull() ?: return null
        if (!uuid.toString().equals(id, ignoreCase = true)) return null
        val file = File(File(root, uuid.toString()), ARCHIVE_NAME)
        return file.takeIf { it.canonicalFile == it.absoluteFile }
    }

    private fun <T> readArchive(path: String, selected: Uri?, use: (File) -> T): T {
        if (selected != null && path == selected.toString()) {
            if (!exports.isDirectory && !exports.mkdirs()) throw Failure("save_file_access")
            val staged = File.createTempFile("restore-", ".zip", exports)
            try {
                resolver.openInputStream(selected)?.use { input ->
                    staged.outputStream().use { output ->
                        val buffer = ByteArray(64 * 1024)
                        var total = 0L
                        while (true) {
                            val count = input.read(buffer)
                            if (count < 0) break
                            total += count
                            if (total > MAX_ARCHIVE_SIZE) throw Failure("invalid_archive")
                            output.write(buffer, 0, count)
                        }
                    }
                } ?: throw Failure("save_file_access")
                return use(staged)
            } finally {
                staged.delete()
            }
        }
        val requested = File(path)
        val id = requested.parentFile?.name
        for (root in listOf(exports, backups)) {
            val file = archiveFile(root, id)
            if (file != null && requested == file && file.isFile) return use(file)
        }
        throw Failure("save_file_access")
    }

    private fun run(result: MethodChannel.Result, useGame: Boolean = false, ioError: String = "save_file_access",
                    operation: () -> Any?) {
        if (useGame && (playbackActive() || !gameTransfer.compareAndSet(false, true))) {
            result.error("save_busy", null, null)
            return
        }
        worker.execute {
            val response = try {
                runCatching(operation)
            } finally {
                if (useGame) gameTransfer.set(false)
            }
            main.post {
                if (detached) return@post
                response.fold(result::success) { error ->
                    val failure = error as? Failure
                    result.error(failure?.code ?: ioError, null, failure?.details)
                }
            }
        }
    }
}
