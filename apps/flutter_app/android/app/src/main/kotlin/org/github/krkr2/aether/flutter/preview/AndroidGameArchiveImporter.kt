package org.github.krkr2.aether.flutter.preview

import android.app.Activity
import android.content.ContentResolver
import android.content.Intent
import android.net.Uri
import android.os.CancellationSignal
import android.os.Environment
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

private const val DOWNLOADS_AUTHORITY = "com.android.providers.downloads.documents"
private val indexedDownloadFile = Regex("msf:[0-9]+")

internal class AndroidGameArchiveImporter(
    private val activity: Activity,
    private val library: File,
    private val chooseDocuments: (Intent, (List<Uri>) -> Unit) -> Unit,
) {
    data class SharedPlacement(val path: String, val layout: String, val conflict: String)

    private data class Document(
        val uri: Uri, val name: String, val id: String, val size: Long?,
    ) {
        val identity = documentIdentity("${uri.authority}\u0000$id")
    }
    private class Selection(val token: String, val documents: List<Document>) {
        val entry: Document get() = documents.first()
        val multipart: Boolean get() = documents.size > 1
        val identity: String = archiveSelectionIdentity(documents.map(Document::identity))
    }
    private class Operation(val handle: Long) {
        val cancellation = CancellationSignal()
        private val nativeLock = Any()
        private var validationHandle = 0L
        private var cancelRequested = false

        fun validate(archive: ByteArray, password: ByteArray): JSONObject {
            val check = NativeRuntime.createArchiveJob()
            if (check == 0L) throw IOException("Could not create an archive reader")
            synchronized(nativeLock) {
                validationHandle = check
                if (cancelRequested) NativeRuntime.cancelArchiveJob(check)
            }
            try {
                val reply = NativeRuntime.runArchiveJob(check, archive, null, password)
                    ?: throw IOException("Archive reader failed")
                return JSONObject(reply)
            } finally {
                synchronized(nativeLock) {
                    validationHandle = 0
                    NativeRuntime.destroyArchiveJob(check)
                }
            }
        }

        fun cancel() {
            synchronized(nativeLock) {
                cancelRequested = true
                NativeRuntime.cancelArchiveJob(handle)
                if (validationHandle != 0L) NativeRuntime.cancelArchiveJob(validationHandle)
            }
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

    fun inspect(
        token: String?, password: String?, extract: Boolean, placement: SharedPlacement?,
        result: MethodChannel.Result,
    ) {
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
            val reply = runCatching { perform(selected, work, password.orEmpty(), extract, placement) }
            activity.runOnUiThread {
                operation = null
                NativeRuntime.destroyArchiveJob(handle)
                if (selection !== selected) {
                    result.success(mapOf("cancelled" to true))
                    return@runOnUiThread
                }
                val completion = reply.getOrNull()
                val gamePath = completion?.get("gamePath") as? String
                val published = extract && (!gamePath.isNullOrEmpty() ||
                    (placement != null && completion?.get("status") == 0))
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
        return Document(uri, name, id, info?.second?.takeIf { it > 0 })
    }

    @Suppress("DEPRECATION")
    private fun stableDocumentIdentity(document: Document, cancellation: CancellationSignal): String {
        val authority = document.uri.authority
        if (authority != DOWNLOADS_AUTHORITY) return document.identity
        val descriptorPath = if (indexedDownloadFile.matches(document.id)) {
            try {
                application.contentResolver.openFileDescriptor(document.uri, "r", cancellation)?.use { file ->
                    if (!OsConstants.S_ISREG(Os.fstat(file.fileDescriptor).st_mode)) return@use null
                    Os.readlink("/proc/self/fd/${file.fd}")
                }
            } catch (_: ErrnoException) {
                null
            } catch (_: IOException) {
                null
            } catch (_: SecurityException) {
                null
            }
        } else null
        return localDownloadArchiveIdentity(
            authority, document.id, Environment.getExternalStorageDirectory().path, descriptorPath,
        ) ?: document.identity
    }

    private fun perform(
        selected: Selection, work: Operation, password: String, extract: Boolean, placement: SharedPlacement?,
    ): Map<String, Any?> {
        work.cancellation.throwIfCanceled()
        val managed = library.canonicalFile
        if (managed != File(application.filesDir.canonicalFile, "games") || !managed.isDirectory) {
            throw IOException("Game library is unavailable")
        }
        val sharedDestination = placement?.let { existingDestination(it.path) }
        val title = selected.entry.name.substringBeforeLast('.').ifEmpty { selected.entry.name }
        if (!cleaned) {
            if (staging.exists() && !staging.deleteRecursively()) throw IOException("Could not clear old imports")
            cleaned = true
        }
        var identity = selected.identity
        if (placement == null) {
            val exact = existingArchiveGame(managed, identity)
            if (exact != null) return if (extract) completed(exact, title) else mapOf("status" to 0)

            val stableParts = selected.documents.map { stableDocumentIdentity(it, work.cancellation) }
            work.cancellation.throwIfCanceled()
            identity = archiveSelectionIdentity(stableParts)
            if (identity != selected.identity) {
                val existing = existingArchiveGame(managed, identity)
                    ?: legacyMixedArchiveIdentities(selected.documents.map(Document::identity), stableParts)
                        .mapNotNull { existingArchiveGame(managed, it) }.singleOrNull()
                if (existing != null) return if (extract) completed(existing, title) else mapOf("status" to 0)
            }
        }
        val destination = File(managed, "archive-$identity")
        val namedOwner = File(managed, "archive-n2system-$identity")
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
        if (placement != null && sharedDestination != null) {
            return extractIntoExisting(selected, work, archive, password, placement, sharedDestination, title)
        }

        val output = File(folder, "output")
        if (extract && output.exists() && !output.deleteRecursively()) throw IOException("Could not reset extraction")
        val json = NativeRuntime.runArchiveJob(
            work.handle, archive.absolutePath.toByteArray(),
            if (extract) output.absolutePath.toByteArray() else null, password.toByteArray(),
        ) ?: throw IOException("Archive reader failed")
        val reply = JSONObject(json)
        val status = reply.optInt("status", -1)
        if (selected.multipart && (!extract || status == 0)) {
            if (!memberNamesMatch(reply, selected)) {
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
        val importedTitle = if (selected.multipart) reply.optString("archiveName").ifEmpty { title } else title
        val runtime = NativeRuntime.inspect(root.path.toByteArray(), false, false, null)
            ?.let { JSONObject(it).optString("runtime") }
        work.cancellation.throwIfCanceled()
        if (runtime == "n2system") {
            val game = publishNamedArchiveGame(File(rootPath), File(outputPath), namedOwner)
            return completed(game, importedTitle)
        }
        if (!root.renameTo(destination)) throw IOException("Could not publish the imported game")
        return completed(destination, importedTitle)
    }

    private fun extractIntoExisting(
        selected: Selection, work: Operation, archive: File, password: String,
        placement: SharedPlacement, destination: File, title: String,
    ): Map<String, Any?> {
        val source = archive.absolutePath.toByteArray()
        val secret = password.toByteArray()
        // The native catalog derives its volume set from the staged directory.
        // Authenticate it before opening the shared extraction transaction.
        val catalog = work.validate(source, secret)
        val status = catalog.optInt("status", -1)
        if (catalog.optBoolean("cancelled")) return catalog.values() - "memberNames"
        if ((status == 0 || selected.multipart) && !memberNamesMatch(catalog, selected)) {
            return mapOf("status" to -1, "message" to activity.getString(R.string.archive_select_parts))
        }
        if (status != 0) return catalog.values() - "memberNames"
        if (catalog.optBoolean("encrypted") && password.isEmpty()) {
            return mapOf("status" to -1, "requiresPassword" to true)
        }
        work.cancellation.throwIfCanceled()
        if (existingDestination(placement.path) != destination) throw IOException("Game directory changed")
        val json = NativeRuntime.runArchiveJobTo(
            work.handle, source, destination.path.toByteArray(), secret,
            placement.layout.toByteArray(), placement.conflict.toByteArray(),
        ) ?: throw IOException("Archive reader failed")
        val reply = JSONObject(json)
        val fields = reply.values() - "memberNames" - "directFile" - "gamePath"
        if (reply.optInt("status", -1) != 0) return fields

        val path = reply.optString("gamePath").takeIf(String::isNotEmpty)
        val game = path?.let { runCatching { AndroidGameText.managedGame(library, it) }.getOrNull() }
        val alias = game?.let { publishedArchivePath(File(placement.path), destination, it) }
        val directFile = reply.optString("directFile")
        if (alias == null || (directFile.isEmpty() && game?.isDirectory != true) ||
            (directFile.isNotEmpty() && (game?.isFile != true || game.name != directFile))) return fields

        val importedTitle = if (selected.multipart) reply.optString("archiveName").ifEmpty { title } else title
        return fields + buildMap {
            put("gamePath", alias.path)
            put("title", importedTitle)
            if (directFile.isNotEmpty()) put("directFile", directFile)
        }
    }

    private fun existingDestination(path: String): File =
        AndroidGameText.managedGame(library, path).takeIf(File::isDirectory)
            ?: throw IOException("Expected an existing game directory")

    private fun memberNamesMatch(reply: JSONObject, selected: Selection): Boolean {
        val listed = reply.optJSONArray("memberNames")
        val members = if (listed == null) emptyList() else (0 until listed.length()).map(listed::getString)
        return archiveMemberNamesMatch(selected.documents.map(Document::name), members)
    }

    private fun existingArchiveGame(managed: File, identity: String): File? {
        val flat = File(managed, "archive-$identity")
        if (ownedDirectoryExists(flat)) return flat
        val named = File(managed, "archive-n2system-$identity")
        return if (ownedDirectoryExists(named)) namedImportedGame(managed, named) else null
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

internal fun archiveSelectionIdentity(parts: List<String>): String =
    if (parts.size == 1) parts.single()
    else documentIdentity("volume-set\u0000" + parts.sorted().joinToString("\u0000"))

internal fun legacyMixedArchiveIdentities(exact: List<String>, stable: List<String>): List<String> {
    val changed = exact.indices.filter { exact[it] != stable[it] }
    // Old split archives may have been imported while only some parts were indexed.
    // Keep the exact and stable lookups for all sets, and bound the old mixed combinations.
    if (changed.size !in 2..8) return emptyList()
    return (1 until (1 shl changed.size) - 1).map { mask ->
        val parts = exact.toMutableList()
        changed.forEachIndexed { index, part ->
            if (mask and (1 shl index) != 0) parts[part] = stable[part]
        }
        archiveSelectionIdentity(parts)
    }
}

internal fun localDownloadArchiveIdentity(
    authority: String, id: String, primaryStorage: String, descriptorPath: String?,
): String? {
    if (authority != DOWNLOADS_AUTHORITY) return null
    // Downloads can assign a MediaStore ID to a previously unindexed file.
    // Use its granted descriptor to recover the same full local path.
    val path = when {
        id.startsWith("raw:") -> id.removePrefix("raw:")
        indexedDownloadFile.matches(id) -> descriptorPath ?: return null
        else -> return null
    }
    if (path.endsWith(" (deleted)")) return null
    val localPath = AndroidLegacyMediaPaths(primaryStorage).normalize(path) ?: return null
    if (!localPath.startsWith("$primaryStorage/${Environment.DIRECTORY_DOWNLOADS}/")) return null
    return documentIdentity("$authority\u0000raw:$localPath")
}

internal fun archiveMemberNamesMatch(selected: List<String>, listed: List<String>): Boolean =
    if (listed.isEmpty()) selected.size == 1 else selected.size == listed.size && selected.toSet() == listed.toSet()

internal fun publishNamedArchiveGame(root: File, output: File, owner: File): File {
    // Smart extraction has already chosen the member directory or archive name.
    val leaf = root.name
    if (!validDocumentName(leaf)) throw IOException("Invalid archive game name")
    val wrapper = File(output.parentFile, "named-game")
    if (!wrapper.mkdir()) throw IOException("Could not stage the imported game")
    try {
        if (!root.renameTo(File(wrapper, leaf)) || !wrapper.renameTo(owner)) {
            throw IOException("Could not publish the imported game")
        }
        return File(owner, leaf)
    } finally {
        wrapper.deleteRecursively()
    }
}

internal fun publishedArchivePath(alias: File, destination: File, entry: File): File? {
    if (entry == destination) return alias
    val prefix = destination.path + File.separator
    return entry.path.takeIf { it.startsWith(prefix) }?.removePrefix(prefix)?.let { File(alias, it) }
}
