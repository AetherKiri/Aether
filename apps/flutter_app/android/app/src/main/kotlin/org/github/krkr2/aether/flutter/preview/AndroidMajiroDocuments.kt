package org.github.krkr2.aether.flutter.preview

import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.util.UUID
import java.util.concurrent.Executor

internal class AndroidMajiroDocuments(
    private val cache: File,
    private val worker: Executor,
    private val exportFailed: () -> Unit,
) {
    enum class Request(val operation: String, val extension: String, val mime: String) {
        LOAD("majiro_external_load", "sav", "*/*"),
        SAVE("majiro_external_save", "sav", "application/octet-stream"),
        TEXT("majiro_export_text", "txt", "text/plain");

        fun title(suggestion: String): String {
            val name = suggestion.replace('\\', '/').substringAfterLast('/')
                .filterNot(Char::isISOControl).takeUnless { it == "." || it == ".." }.orEmpty()
                .ifBlank { "Majiro" }
            return if (name.endsWith(".$extension", ignoreCase = true)) name else "$name.$extension"
        }
    }

    class Selection(val file: File, val output: (() -> OutputStream?)?) {
        fun discard() = file.parentFile?.deleteRecursively()
    }

    // Only the playback owner retains selections. Document streams run on the worker.
    private var input: Selection? = null
    private val exports = mutableListOf<Selection>()
    @Volatile private var closed = false

    fun stage(
        request: Request,
        read: () -> InputStream?,
        write: () -> OutputStream?,
        complete: (Selection?) -> Unit,
    ) {
        worker.execute {
            val directory = File(cache, "majiro-${UUID.randomUUID()}")
            if (closed || !directory.mkdir()) {
                complete(null)
                return@execute
            }
            val file = File(directory, "document.${request.extension}")
            val selected = runCatching {
                if (request == Request.LOAD) {
                    read()?.use { source -> file.outputStream().use { copyImport(source, it) } } ?: throw IOException()
                    Selection(file, null)
                } else {
                    Selection(file, write)
                }
            }.getOrNull()
            if (selected == null) directory.deleteRecursively()
            complete(selected)
        }
    }

    fun retain(selection: Selection) {
        if (selection.output == null) input = selection else exports.add(selection)
    }

    fun nextRequest() {
        // Majiro consumes its previous path before asking to open another document.
        input?.let(::discard)
        input = null
    }

    fun discard(selection: Selection) {
        worker.execute { selection.discard() }
    }

    private fun copyImport(input: InputStream, output: OutputStream) {
        val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
        while (!closed) {
            val length = input.read(buffer)
            if (length < 0) return
            output.write(buffer, 0, length)
        }
        throw IOException("Majiro session closed during document import")
    }

    fun publishCompleted() {
        val iterator = exports.iterator()
        while (iterator.hasNext()) {
            val selection = iterator.next()
            // The pinned runtime renames the completed draft to this path.
            if (!selection.file.isFile) continue
            iterator.remove()
            worker.execute {
                try {
                    selection.output?.invoke()?.use { destination ->
                        selection.file.inputStream().use { it.copyTo(destination) }
                    } ?: throw IOException()
                } catch (_: IOException) {
                    exportFailed()
                } catch (_: SecurityException) {
                    exportFailed()
                } finally {
                    selection.discard()
                }
            }
        }
    }

    fun close() {
        closed = true
        nextRequest()
        publishCompleted()
        exports.forEach(::discard)
        exports.clear()
    }
}
