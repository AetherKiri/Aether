package org.github.krkr2.aether.flutter.preview

import android.app.Activity
import android.content.ContentResolver
import android.content.Intent
import android.net.Uri
import android.os.CancellationSignal
import android.os.OperationCanceledException
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import android.util.Log
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.util.UUID
import java.util.concurrent.Executors

internal class AndroidGameArchiveImporter(
    private val activity: Activity,
    private val library: File,
    private val chooseDocuments: (Intent, (List<Uri>) -> Unit) -> Unit,
) {
    private data class Document(
        val uri: Uri, val name: String, val identity: String, val size: Long?,
    )
    private class Selection(val token: String, val documents: List<Document>) {
        val entry: Document get() = documents.first()
        val multipart: Boolean get() = documents.size > 1
        val identity: String = if (multipart) {
            documentIdentity("volume-set\u0000" + documents.map(Document::identity).sorted().joinToString("\u0000"))
        } else entry.identity
    }
    private class Operation(val handle: Long) {
        val cancellation = CancellationSignal()

        fun cancel() {
            NativeRuntime.cancelArchiveJob(handle)
            cancellation.cancel()
        }
    }

    private val application = activity.applicationContext
    private val staging = File(application.cacheDir, "game-archive-imports")
    private var picker: MethodChannel.Result? = null
    private var selection: Selection? = null
    private var operation: Operation? = null
    val busy: Boolean get() = picker != null || selection != null || operation != null

    fun choose(result: MethodChannel.Result) {
        if (busy) {
            result.error("import_busy", activity.getString(R.string.import_busy), null)
            return
        }
        picker = result
        chooseDocuments(
            Intent(Intent.ACTION_OPEN_DOCUMENT)
                .addCategory(Intent.CATEGORY_OPENABLE)
                .setType("*/*")
                .putExtra(Intent.EXTRA_ALLOW_MULTIPLE, true)
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION),
        ) { uris ->
            if (picker !== result) return@chooseDocuments
            if (uris.isEmpty()) {
                picker = null
                result.success(null)
            } else {
                worker.execute {
                    val selected = runCatching {
                        Selection(UUID.randomUUID().toString(), uris.map(::readDocument).sortedBy(Document::name))
                    }
                    activity.runOnUiThread {
                        if (picker !== result) return@runOnUiThread
                        picker = null
                        selected.onSuccess {
                            if (it.documents.map(Document::name).toSet().size != it.documents.size) {
                                result.error("archive_parts", activity.getString(R.string.archive_select_parts), null)
                                return@runOnUiThread
                            }
                            selection = it
                            result.success(buildMap {
                                put("path", it.entry.name)
                                put("archiveToken", it.token)
                                if (it.multipart) put("volumeCount", it.documents.size.toString())
                            })
                        }.onFailure { reportFailure(result, it) }
                    }
                }
            }
        }
    }

    fun inspect(token: String?, password: String?, extract: Boolean, result: MethodChannel.Result) {
        val selected = selection
        if (selected == null || selected.token != token) {
            result.error("archive_import_failed", activity.getString(R.string.archive_import_failed), null)
            return
        }
        if (operation != null) {
            result.error("import_busy", activity.getString(R.string.import_busy), null)
            return
        }
        val handle = NativeRuntime.createArchiveJob()
        if (handle == 0L) {
            result.error("archive_import_failed", activity.getString(R.string.archive_import_failed), null)
            return
        }
        val work = Operation(handle)
        operation = work
        worker.execute {
            val reply = runCatching { perform(selected, work, password.orEmpty(), extract) }
            activity.runOnUiThread {
                operation = null
                NativeRuntime.destroyArchiveJob(handle)
                if (selection !== selected) {
                    result.success(mapOf("cancelled" to true))
                    return@runOnUiThread
                }
                val gamePath = reply.getOrNull()?.get("gamePath") as? String
                val published = extract && !gamePath.isNullOrEmpty()
                if (work.cancellation.isCanceled && !published) {
                    result.success(mapOf("cancelled" to true))
                    return@runOnUiThread
                }
                reply.onSuccess(result::success).onFailure {
                    if (it is OperationCanceledException) result.success(mapOf("cancelled" to true))
                    else reportFailure(result, it)
                }
            }
        }
    }

    fun progress(): Int = operation?.let { NativeRuntime.archiveJobProgress(it.handle) } ?: -1

    fun cancel() {
        operation?.cancel()
    }

    fun discard(token: String?) {
        val selected = selection ?: return
        if (selected.token != token) return
        selection = null
        cancel()
        worker.execute { File(staging, selected.token).deleteRecursively() }
    }

    fun detach() {
        picker = null
        discard(selection?.token)
    }

    private fun readDocument(uri: Uri): Document {
        if (uri.scheme != ContentResolver.SCHEME_CONTENT || uri.authority.isNullOrEmpty()) {
            throw IOException("Expected a selected document")
        }
        val id = if (DocumentsContract.isDocumentUri(application, uri)) {
            DocumentsContract.getDocumentId(uri)
        } else uri.toString()
        val info = application.contentResolver.query(
            uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null,
        )?.use { cursor ->
            if (!cursor.moveToFirst()) return@use null
            val name = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                .takeIf { it >= 0 }?.let(cursor::getString)
            val size = cursor.getColumnIndex(OpenableColumns.SIZE)
                .takeIf { it >= 0 && !cursor.isNull(it) }?.let(cursor::getLong)
            name to size
        }
        val name = info?.first?.takeIf(::validDocumentName) ?: "Archive"
        return Document(
            uri, name,
            documentIdentity("${uri.authority}\u0000$id"), info?.second?.takeIf { it > 0 },
        )
    }

    private fun perform(
        selected: Selection, work: Operation, password: String, extract: Boolean,
    ): Map<String, Any> {
        work.cancellation.throwIfCanceled()
        val managed = library.canonicalFile
        if (managed != File(application.filesDir.canonicalFile, "games") || !managed.isDirectory) {
            throw IOException("Game library is unavailable")
        }
        val destination = File(managed, "archive-${selected.identity}")
        val title = selected.entry.name.substringBeforeLast('.').ifEmpty { selected.entry.name }
        if (!cleaned) {
            if (staging.exists() && !staging.deleteRecursively()) throw IOException("Could not clear old imports")
            cleaned = true
        }
        if (ownedDirectoryExists(destination)) {
            return if (extract) completed(destination, title) else mapOf("status" to 0)
        }
        val folder = File(staging, selected.token)
        val source = File(folder, "source")
        if (!source.isDirectory && !source.mkdirs()) throw IOException("Could not stage the selected archive")
        for (document in selected.documents) {
            work.cancellation.throwIfCanceled()
            val archive = File(source, document.name)
            if (!archive.isFile) copySelectedArchive(document, archive, work.cancellation)
        }
        val archive = File(source, selected.entry.name)
        work.cancellation.throwIfCanceled()

        val output = File(folder, "output")
        if (extract && output.exists() && !output.deleteRecursively()) throw IOException("Could not reset extraction")
        val json = NativeRuntime.runArchiveJob(
            work.handle, archive.absolutePath.toByteArray(),
            if (extract) output.absolutePath.toByteArray() else null, password.toByteArray(),
        ) ?: throw IOException("Archive reader failed")
        val reply = JSONObject(json)
        val status = reply.optInt("status", -1)
        if (selected.multipart && (!extract || status == 0)) {
            val listed = reply.optJSONArray("memberNames")
            val members = if (listed == null) emptySet() else (0 until listed.length()).map(listed::getString).toSet()
            if (members != selected.documents.map(Document::name).toSet()) {
                return mapOf("status" to -1, "message" to activity.getString(R.string.archive_select_parts))
            }
        }
        if (!extract || status != 0) {
            // The volume list is used above and is not part of the Flutter reply.
            return reply.keys().asSequence().filter { it != "memberNames" }.associateWith(reply::get)
        }
        work.cancellation.throwIfCanceled()
        val path = reply.optString("gamePath")
        // The shared planner may report a single loose file without a game root.
        // A lone startup.tjs is nevertheless a complete KiriKiri project.
        val game = if (path.isEmpty()) {
            output.listFiles()?.singleOrNull { it.isFile && it.name.equals("startup.tjs", ignoreCase = true) }
        } else File(path)
        val root = if (game?.isFile == true) game.parentFile else game
        val outputPath = output.canonicalPath
        val rootPath = root?.canonicalPath
        if (root == null || !root.isDirectory || rootPath == null ||
            (rootPath != outputPath && !rootPath.startsWith(outputPath + File.separator))) {
            return mapOf("status" to -1, "message" to activity.getString(R.string.archive_no_game))
        }
        if (!root.renameTo(destination)) throw IOException("Could not publish the imported game")
        val importedTitle = if (selected.multipart) reply.optString("archiveName").ifEmpty { title } else title
        return completed(destination, importedTitle)
    }

    private fun ownedDirectoryExists(path: File): Boolean = try {
        if (!OsConstants.S_ISDIR(Os.lstat(path.path).st_mode)) throw IOException("Invalid game directory")
        true
    } catch (error: ErrnoException) {
        if (error.errno != OsConstants.ENOENT) throw error
        false
    }

    private fun copySelectedArchive(selected: Document, target: File, cancellation: CancellationSignal) {
        var complete = false
        try {
            val file = application.contentResolver.openAssetFileDescriptor(selected.uri, "r", cancellation)
                ?: throw IOException("Could not read the selected archive")
            file.use {
                it.createInputStream().use { source ->
                    // A cloud provider can leave its pipe blocked after the document is opened.
                    cancellation.setOnCancelListener {
                        closer.execute { runCatching { source.close() } }
                    }
                    try {
                        target.outputStream().buffered().use { output ->
                            val buffer = ByteArray(128 * 1024)
                            var total = 0L
                            while (true) {
                                cancellation.throwIfCanceled()
                                val bytes = source.read(buffer)
                                if (bytes < 0) break
                                output.write(buffer, 0, bytes)
                                total += bytes
                            }
                            if (selected.size != null && selected.size != total) throw IOException("Incomplete archive")
                        }
                    } finally {
                        cancellation.setOnCancelListener(null)
                    }
                }
            }
            cancellation.throwIfCanceled()
            complete = true
        } finally {
            if (!complete) target.delete()
        }
    }

    private fun completed(destination: File, title: String): Map<String, Any> =
        mapOf("status" to 0, "gamePath" to destination.absolutePath, "title" to title)

    private fun reportFailure(result: MethodChannel.Result, error: Throwable) {
        Log.w("AetherImport", "Could not read the selected game archive", error)
        result.error("archive_import_failed", activity.getString(R.string.archive_import_failed), null)
    }

    private companion object {
        val worker = Executors.newSingleThreadExecutor { Thread(it, "AetherGameArchiveImport") }
        val closer = Executors.newSingleThreadExecutor { Thread(it, "AetherGameArchiveClose") }
        // The shared worker serializes recovery and extraction across Activity recreation.
        var cleaned = false
    }
}
