package org.github.krkr2.aether.flutter.preview

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ContentResolver
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import android.util.Log
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.Executors

internal class AndroidGameFolderImporter(
    private val activity: Activity,
    private val library: File,
    private val requestFolder: Int = 30572,
    private val includeTreeUri: Boolean = false,
) {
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
        val game = File(library, identity)
        val alreadyCopied = game.isDirectory
        if (!alreadyCopied) {
            val staging = File(cache, "game-import-${UUID.randomUUID()}")
            if (!staging.mkdir()) throw IOException("Could not create an import directory")
            try {
                copyFiles(tree, rootId, resolver, staging)
                if (!staging.renameTo(game)) throw IOException("Could not publish the imported game")
            } finally {
                staging.deleteRecursively()
            }
        }
        // The game owns this private copy. No URI grant is required to reopen
        // or save; reselecting the source keeps the existing local saves.
        val result = mapOf("path" to game.absolutePath, "title" to title)
        return if (includeTreeUri) result + mapOf("treeUri" to tree.toString(), "alreadyCopied" to alreadyCopied.toString())
        else result
    }

    private fun copyFiles(tree: Uri, rootId: String, resolver: ContentResolver, staging: File) {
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

    private companion object {
        val worker = Executors.newSingleThreadExecutor { Thread(it, "AetherGameImport") }
    }
}

internal fun documentIdentity(value: String): String = MessageDigest.getInstance("SHA-256")
    .digest(value.toByteArray()).joinToString("") { "%02x".format(it.toInt() and 0xff) }

internal fun validDocumentName(name: String): Boolean = name.isNotEmpty() && name != "." && name != ".." &&
    name.none { it == '/' || it == '\\' || it == '\u0000' }
