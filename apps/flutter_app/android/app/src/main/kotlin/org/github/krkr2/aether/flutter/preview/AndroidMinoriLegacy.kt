package org.github.krkr2.aether.flutter.preview

import android.content.ContentResolver
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import java.io.DataInputStream
import java.io.EOFException
import java.io.File
import java.io.IOException
import java.io.InterruptedIOException
import java.util.UUID

internal object AndroidMinoriLegacy {
    private val slotNames = (1..10).map { "slot-${it.toString().padStart(2, '0')}.sav" }.toSet()
    private val slotMagic = "MINORISV".toByteArray()

    class InvalidSource : IOException("Invalid Minori legacy folder")

    fun <T> withSource(
        resolver: ContentResolver, tree: Uri, cache: File, cancelled: () -> Boolean,
        recover: (File) -> T,
    ): T {
        if (tree.scheme != ContentResolver.SCHEME_CONTENT || !DocumentsContract.isTreeUri(tree)) {
            throw InvalidSource()
        }
        val rootId = DocumentsContract.getTreeDocumentId(tree)
        val root = File(cache, "minori-recovery-${UUID.randomUUID()}")
        if (!root.mkdir()) throw IOException("Could not stage Minori saves")
        try {
            val source = Children(resolver, tree, cancelled)
            val rootEntries = source.find(rootId) { name, folder ->
                name == if (folder) "save" else "system.dat"
            }
            val slots = rootEntries["save"]?.let { id ->
                source.find(id) { name, folder -> !folder && name in slotNames }
            }.orEmpty()
            val save = File(root, "save")
            if (!save.mkdir()) throw IOException("Could not stage Minori slots")
            var hasSlot = false
            for ((name, id) in slots) {
                if (source.copy(id, File(save, name), validateSlot = true)) hasSlot = true
            }
            if (hasSlot) rootEntries["system.dat"]?.let { source.copy(it, File(root, "system.dat")) }
            source.checkActive()
            return recover(root)
        } finally {
            root.deleteRecursively()
        }
    }

    private class Children(
        private val resolver: ContentResolver, private val tree: Uri, private val cancelled: () -> Boolean,
    ) {
        fun checkActive() {
            if (cancelled()) throw InterruptedIOException()
        }

        fun find(parent: String, accept: (String, Boolean) -> Boolean): Map<String, String> = buildMap {
            checkActive()
            val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, parent)
            val projection = arrayOf(Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME, Document.COLUMN_MIME_TYPE)
            val entries = resolver.query(children, projection, null, null, null) ?: throw InvalidSource()
            entries.use { cursor ->
                val nameColumn = cursor.getColumnIndexOrThrow(Document.COLUMN_DISPLAY_NAME)
                val idColumn = cursor.getColumnIndexOrThrow(Document.COLUMN_DOCUMENT_ID)
                val mimeColumn = cursor.getColumnIndexOrThrow(Document.COLUMN_MIME_TYPE)
                while (cursor.moveToNext()) {
                    checkActive()
                    val name = cursor.getString(nameColumn) ?: continue
                    if (!accept(name, cursor.getString(mimeColumn) == Document.MIME_TYPE_DIR)) continue
                    val id = cursor.getString(idColumn)
                    if (id.isNullOrEmpty() || id == parent || put(name, id) != null) throw InvalidSource()
                }
            }
        }

        fun copy(id: String, destination: File, validateSlot: Boolean = false): Boolean {
            checkActive()
            val document = DocumentsContract.buildDocumentUriUsingTree(tree, id)
            val stream = resolver.openInputStream(document) ?: throw InvalidSource()
            DataInputStream(stream).use { input ->
                if (validateSlot) {
                    // Avoid copying unrecognized data or reading its optional system file.
                    val header = ByteArray(slotMagic.size)
                    try {
                        input.readFully(header)
                    } catch (_: EOFException) {
                        return false
                    }
                    if (!header.contentEquals(slotMagic)) return false
                }
                destination.outputStream().use { output ->
                    if (validateSlot) output.write(slotMagic)
                    val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
                    while (true) {
                        checkActive()
                        val count = input.read(buffer)
                        if (count < 0) break
                        output.write(buffer, 0, count)
                    }
                }
            }
            return true
        }
    }
}
