package org.github.krkr2.aether.flutter.preview

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ContentResolver
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import android.util.JsonReader
import android.util.JsonToken
import android.util.Log
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.Executors

internal const val LEGACY_TEXT_ENCODING_ARGUMENT = "legacyTextEncoding"
private const val GAME_TEXT_CONFIG_NAME = "aether_config.json"
private const val MAX_GAME_TEXT_CONFIG_BYTES = 1024 * 1024
private const val GAME_FOLDER_REQUEST = 30572
private val portableEncodings = setOf("CP932", "GBK", "GB18030", "BIG5", "CP949", "UTF-8")

internal class AndroidGameFolderImporter private constructor(
    private val activity: Activity,
    private val library: File,
    private val requestFolder: Int,
    private val includeTreeUri: Boolean,
    private val preserveSourceName: ((File) -> Boolean)?,
) {
    constructor(activity: Activity, library: File, requestFolder: Int = GAME_FOLDER_REQUEST, includeTreeUri: Boolean = false) :
        this(activity, library, requestFolder, includeTreeUri, null)

    constructor(activity: Activity, library: File, preserveSourceName: (File) -> Boolean) :
        this(activity, library, GAME_FOLDER_REQUEST, false, preserveSourceName)

    private var pending: MethodChannel.Result? = null

    @Suppress("DEPRECATION")
    fun choose(result: MethodChannel.Result) {
        if (pending != null) {
            result.error("import_busy", activity.getString(R.string.import_busy), null)
            return
        }
        pending = result
        try {
            activity.startActivityForResult(
                Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
                    .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_PREFIX_URI_PERMISSION),
                requestFolder,
            )
        } catch (_: ActivityNotFoundException) {
            pending = null
            result.error("folder_picker_unavailable", activity.getString(R.string.folder_picker_unavailable), null)
        }
    }

    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != requestFolder) return false
        val result = pending ?: return true
        val tree = data?.data
        if (resultCode != Activity.RESULT_OK || tree == null) {
            pending = null
            result.success(null)
            return true
        }
        val application = activity.applicationContext
        worker.execute {
            val folder = try {
                copyTree(tree, application.contentResolver, application.cacheDir)
            } catch (error: Exception) {
                Log.w("AetherImport", "Could not copy the selected game folder", error)
                null
            }
            activity.runOnUiThread {
                if (pending !== result) return@runOnUiThread
                pending = null
                if (folder == null) result.error("folder_import_failed", activity.getString(R.string.folder_import_failed), null)
                else result.success(folder)
            }
        }
        return true
    }

    fun detach() {
        pending = null
    }

    private fun copyTree(tree: Uri, resolver: ContentResolver, cache: File): Map<String, String> {
        if (!DocumentsContract.isTreeUri(tree)) throw IOException("Expected a game folder URI")
        val rootId = DocumentsContract.getTreeDocumentId(tree)
        val rootUri = DocumentsContract.buildDocumentUriUsingTree(tree, rootId)
        val title = resolver.query(rootUri, arrayOf(Document.COLUMN_DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        } ?: throw IOException("Could not read the game folder name")
        val identity = documentIdentity("${tree.authority}\u0000$rootId")
        val (game, alreadyCopied) = importDocumentFolder(library, cache, identity, title, preserveSourceName) { staging ->
            copyDocumentTree(tree, resolver, staging)
        }
        // The game owns this private copy. No URI grant is required to reopen
        // or save; reselecting the source keeps the existing local saves.
        val result = mapOf("path" to game.absolutePath, "title" to title)
        if (includeTreeUri) return result + mapOf("treeUri" to tree.toString(), "alreadyCopied" to alreadyCopied.toString())
        if (!alreadyCopied) return result
        val encoding = runCatching { readLegacyTextEncoding(tree, rootId, resolver) }.getOrNull() ?: return result
        return result + (LEGACY_TEXT_ENCODING_ARGUMENT to encoding)
    }

    private fun readLegacyTextEncoding(tree: Uri, rootId: String, resolver: ContentResolver): String? {
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, rootId)
        val projection = arrayOf(Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME, Document.COLUMN_MIME_TYPE)
        val configId = resolver.query(children, projection, null, null, null)?.use { cursor ->
            val id = cursor.getColumnIndexOrThrow(Document.COLUMN_DOCUMENT_ID)
            val name = cursor.getColumnIndexOrThrow(Document.COLUMN_DISPLAY_NAME)
            val mime = cursor.getColumnIndexOrThrow(Document.COLUMN_MIME_TYPE)
            portableEncodingDocument(rootId, generateSequence {
                if (cursor.moveToNext()) FolderDocument(cursor.getString(id), cursor.getString(name), cursor.getString(mime))
                else null
            })
        } ?: return null
        val config = DocumentsContract.buildDocumentUriUsingTree(tree, configId)
        return resolver.openInputStream(config)?.use(::readLegacyEncodingConfig)
    }

    private companion object {
        val worker = Executors.newSingleThreadExecutor { Thread(it, "AetherGameImport") }
    }
}

internal data class FolderDocument(val id: String?, val name: String?, val mime: String?)

internal fun portableEncodingDocument(rootId: String, rootEntries: Sequence<FolderDocument>): String? {
    val config = rootEntries.filter { it.name == GAME_TEXT_CONFIG_NAME }.take(2).toList().singleOrNull()
        ?: return null
    if (config.mime.isNullOrEmpty() || config.mime == Document.MIME_TYPE_DIR) return null
    return config.id?.takeIf { it.isNotEmpty() && it != rootId }
}

internal fun readGameFolderConfig(input: InputStream): String? {
    val bytes = ByteArrayOutputStream()
    val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
    while (bytes.size() < MAX_GAME_TEXT_CONFIG_BYTES) {
        val count = input.read(buffer, 0, minOf(buffer.size, MAX_GAME_TEXT_CONFIG_BYTES - bytes.size()))
        if (count == -1) return bytes.toByteArray().decodeToString(throwOnInvalidSequence = true)
        if (count == 0) return null
        bytes.write(buffer, 0, count)
    }
    return if (input.read() == -1) bytes.toByteArray().decodeToString(throwOnInvalidSequence = true) else null
}

internal fun portableLegacyEncoding(hasExplicitEncoding: Boolean, value: Any?): String? =
    (value as? String)?.takeIf { !hasExplicitEncoding && it in portableEncodings }

internal fun readLegacyEncodingConfig(input: InputStream): String? = runCatching {
    val content = readGameFolderConfig(input) ?: return null
    JsonReader(content.reader()).use { reader ->
        var foundText = false
        var explicitEncoding = false
        var fallback: String? = null
        reader.beginObject()
        while (reader.hasNext()) {
            if (reader.nextName() != "text") {
                reader.skipValue()
                continue
            }
            if (foundText) return null
            foundText = true
            reader.beginObject()
            while (reader.hasNext()) {
                when (reader.nextName()) {
                    "encoding" -> {
                        explicitEncoding = true
                        reader.skipValue()
                    }
                    "legacy_encoding" -> {
                        if (fallback != null || reader.peek() != JsonToken.STRING) return null
                        fallback = reader.nextString()
                    }
                    else -> reader.skipValue()
                }
            }
            reader.endObject()
        }
        reader.endObject()
        if (reader.peek() != JsonToken.END_DOCUMENT) return null
        portableLegacyEncoding(explicitEncoding, fallback)
    }
}.getOrNull()

internal fun documentIdentity(value: String): String = MessageDigest.getInstance("SHA-256")
    .digest(value.toByteArray()).joinToString("") { "%02x".format(it.toInt() and 0xff) }

internal fun validDocumentName(name: String): Boolean = name.isNotEmpty() && name != "." && name != ".." &&
    name.none { it == '/' || it == '\\' || it == '\u0000' }

internal fun namedImportedGame(library: File, owner: File): File {
    val directory = AndroidGameText.managedGame(library, owner.path)
    val leaf = directory.list()?.singleOrNull() ?: throw IOException("Expected one imported game directory")
    val game = File(owner, leaf)
    if (!AndroidGameText.managedGame(library, game.path).isDirectory) throw IOException("Invalid imported game directory")
    return game
}

internal fun importDocumentFolder(
    library: File, cache: File, identity: String, title: String, preserveSourceName: ((File) -> Boolean)?,
    copy: (File) -> Unit,
): Pair<File, Boolean> {
    val flat = File(library, identity)
    if (flat.isDirectory) return flat to true
    val owner = File(library, "folder-$identity")
    if (preserveSourceName != null && owner.exists()) return namedImportedGame(library, owner) to true
    val staging = File(cache, "game-import-${UUID.randomUUID()}")
    if (!staging.mkdir()) throw IOException("Could not create an import directory")
    try {
        val contents = File(staging, "contents")
        if (!contents.mkdir()) throw IOException("Could not create a game directory")
        copy(contents)
        if (preserveSourceName?.invoke(contents) == true) {
            // N2System uses the root basename as its fallback product and checkpoint identity.
            if (!validDocumentName(title)) throw IOException("Invalid game folder name")
            val named = File(staging, title)
            if (contents != named && !contents.renameTo(named)) throw IOException("Could not name the imported game")
            if (!staging.renameTo(owner)) throw IOException("Could not publish the imported game")
            return File(owner, title) to false
        }
        if (!contents.renameTo(flat)) throw IOException("Could not publish the imported game")
        return flat to false
    } finally {
        staging.deleteRecursively()
    }
}

internal fun copyDocumentTree(tree: Uri, resolver: ContentResolver, staging: File) {
    val rootId = DocumentsContract.getTreeDocumentId(tree)
    val directories = ArrayDeque<Pair<String, File>>()
    directories.addLast(rootId to staging)
    val visited = mutableSetOf(rootId)
    val projection = arrayOf(Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME, Document.COLUMN_MIME_TYPE)
    while (directories.isNotEmpty()) {
        val (id, directory) = directories.removeFirst()
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, id)
        val entries = resolver.query(children, projection, null, null, null)
            ?: throw IOException("Could not read a selected folder")
        entries.use { cursor ->
            val idColumn = cursor.getColumnIndexOrThrow(Document.COLUMN_DOCUMENT_ID)
            val nameColumn = cursor.getColumnIndexOrThrow(Document.COLUMN_DISPLAY_NAME)
            val mimeColumn = cursor.getColumnIndexOrThrow(Document.COLUMN_MIME_TYPE)
            while (cursor.moveToNext()) {
                val childId = cursor.getString(idColumn) ?: throw IOException("A game entry has no document ID")
                val name = cursor.getString(nameColumn) ?: throw IOException("A game entry has no name")
                if (!validDocumentName(name)) {
                    throw IOException("A game entry has an invalid name")
                }
                val target = File(directory, name)
                if (cursor.getString(mimeColumn) == Document.MIME_TYPE_DIR) {
                    if (!visited.add(childId) || !target.mkdir()) throw IOException("Could not copy a game subfolder")
                    directories.addLast(childId to target)
                } else {
                    if (!target.createNewFile()) throw IOException("Two game entries have the same name")
                    val document = DocumentsContract.buildDocumentUriUsingTree(tree, childId)
                    val input = resolver.openInputStream(document) ?: throw IOException("Could not open a game file")
                    input.use { source -> target.outputStream().use { source.copyTo(it) } }
                }
            }
        }
    }
}
