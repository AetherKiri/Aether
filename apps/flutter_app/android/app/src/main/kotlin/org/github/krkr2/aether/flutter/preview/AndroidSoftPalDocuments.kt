package org.github.krkr2.aether.flutter.preview

import android.content.ContentResolver
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.FileObserver
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.security.DigestOutputStream
import java.security.MessageDigest
import java.util.UUID
import java.util.concurrent.Executors

internal class AndroidSoftPalDocuments(
    private val resolver: ContentResolver,
    private val game: File,
    private val exportFailed: () -> Unit,
) {
    companion object {
        private const val MAX_DOCUMENT = 128L * 1024 * 1024
        // The shared save archive already excludes directories with this prefix.
        private const val STAGING_PREFIX = ".aether-save-stage-softpal-"

        fun intent(fields: Map<String, String>, save: Boolean): Intent {
            val extension = extension(fields["extension"])
            val mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(extension)
            val intent = Intent(if (save) Intent.ACTION_CREATE_DOCUMENT else Intent.ACTION_OPEN_DOCUMENT)
                .addCategory(Intent.CATEGORY_OPENABLE)
                .setType(if (save) mime ?: "application/octet-stream" else "*/*")
            val initial = basename(fields["initial"])
            if (save) {
                val name = initial.ifEmpty { "Untitled" }
                intent.putExtra(Intent.EXTRA_TITLE, if (extension.isNotEmpty() && !name.contains('.')) "$name.$extension" else name)
            } else if (mime != null) {
                intent.putExtra(Intent.EXTRA_MIME_TYPES, arrayOf(mime, "application/octet-stream"))
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val folder = when (fields["folder"]?.toIntOrNull()) {
                    0x00, 0x10 -> "Download"
                    0x05, 0x1a, 0x1c, 0x23 -> "Documents"
                    0x0d -> "Music"
                    0x0e -> "Movies"
                    0x27 -> "Pictures"
                    else -> null
                }
                if (folder != null) {
                    intent.putExtra(DocumentsContract.EXTRA_INITIAL_URI, DocumentsContract.buildDocumentUri(
                        "com.android.externalstorage.documents", "primary:$folder",
                    ))
                }
            }
            return intent
        }

        private fun basename(value: String?) = value.orEmpty().replace('\\', '/').substringAfterLast('/')
            .filterNot(Char::isISOControl).take(120).takeUnless { it == "." || it == ".." }.orEmpty()

        private fun extension(value: String?) = value.orEmpty().trimStart('.').lowercase()
            .takeIf { it.length <= 15 && it.all { ch -> ch in 'a'..'z' || ch in '0'..'9' } }.orEmpty()
    }

    private class Export(val source: File, val destination: Uri, val observer: FileObserver) {
        var lastExport: ByteArray? = null
    }

    private val worker = Executors.newSingleThreadExecutor()
    private val stages = mutableListOf<File>()
    private val exports = mutableListOf<Export>()

    @Synchronized
    fun stage(uri: Uri, save: Boolean, fields: Map<String, String>, complete: (File?) -> Unit) {
        if (worker.isShutdown) {
            complete(null)
            return
        }
        worker.execute {
            val local = runCatching { prepare(uri, save, fields) }.getOrNull()
            if (local == null) exportFailed()
            complete(local)
        }
    }

    private fun prepare(uri: Uri, save: Boolean, fields: Map<String, String>): File {
        // The fixed provider confines the path returned to the game to its original save bank.
        val bank = File(game.canonicalFile, "savedata/softpal")
        if (bank != bank.canonicalFile || (!bank.isDirectory && !bank.mkdirs())) throw IOException()
        val directory = File(bank, STAGING_PREFIX + UUID.randomUUID())
        if (!directory.mkdir()) throw IOException()
        stages.add(directory)
        val name = resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { if (it.moveToFirst()) it.getString(0) else null }
        val suffix = extension(name?.substringAfterLast('.', "")).ifEmpty { extension(fields["extension"]) }
        val fallback = if (suffix.isEmpty()) "document" else "document.$suffix"
        val localName = basename(name).takeIf { it.isNotEmpty() && it.all { ch -> ch in ' '..'~' && ch != ':' } } ?: fallback
        val local = File(directory, localName)
        if (save) watch(local, uri)
        else resolver.openInputStream(uri)?.use { source ->
            local.outputStream().use { copyBounded(source, it) }
        } ?: throw IOException()
        return local
    }

    @Suppress("DEPRECATION") // String paths are the API 24-compatible FileObserver constructor.
    private fun watch(local: File, uri: Uri) {
        lateinit var export: Export
        val observer = object : FileObserver(local.parentFile!!.absolutePath, CLOSE_WRITE or MOVED_TO) {
            override fun onEvent(event: Int, path: String?) {
                if (path == local.name) enqueueExport(export)
            }
        }
        export = Export(local, uri, observer)
        exports.add(export)
        observer.startWatching()
    }

    @Synchronized
    private fun enqueueExport(export: Export) {
        if (!worker.isShutdown) worker.execute { publish(export) }
    }

    private fun publish(export: Export) {
        val source = export.source
        if (!source.isFile) return
        val result = runCatching {
            if (source != source.canonicalFile) throw IOException()
            val snapshot = File.createTempFile("publish-", ".tmp", source.parentFile)
            try {
                val digest = MessageDigest.getInstance("SHA-256")
                source.inputStream().use { input ->
                    DigestOutputStream(snapshot.outputStream(), digest).use { copyBounded(input, it) }
                }
                val fingerprint = digest.digest()
                if (!fingerprint.contentEquals(export.lastExport)) {
                    resolver.openOutputStream(export.destination, "wt")?.use { output ->
                        snapshot.inputStream().use { it.copyTo(output) }
                    } ?: throw IOException()
                    export.lastExport = fingerprint
                }
            } finally {
                snapshot.delete()
            }
        }
        if (result.isFailure) exportFailed()
    }

    @Synchronized
    fun close() {
        if (worker.isShutdown) return
        worker.execute {
            for (export in exports) {
                export.observer.stopWatching()
                publish(export)
            }
            stages.forEach { it.deleteRecursively() }
        }
        worker.shutdown()
    }

    private fun copyBounded(input: InputStream, output: OutputStream) {
        val buffer = ByteArray(64 * 1024)
        var length = 0L
        while (true) {
            val count = input.read(buffer)
            if (count < 0) return
            length += count
            if (length > MAX_DOCUMENT) throw IOException("SoftPal document is too large")
            output.write(buffer, 0, count)
        }
    }
}
