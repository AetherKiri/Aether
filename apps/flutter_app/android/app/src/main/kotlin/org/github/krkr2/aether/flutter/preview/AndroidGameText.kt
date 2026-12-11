package org.github.krkr2.aether.flutter.preview

import android.app.Activity
import android.content.ContentResolver
import android.content.Intent
import android.graphics.Typeface
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.DataInputStream
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.util.UUID
import java.util.concurrent.Executors

internal class AndroidGameText(
    private val activity: Activity,
    private val library: File,
    private val chooseDocument: (Intent, (Uri?) -> Unit) -> Unit,
) {
    companion object {
        private val worker = Executors.newSingleThreadExecutor { Thread(it, "AetherGameText") }
        private const val MAX_FONT_BYTES = 32 * 1024 * 1024

        internal fun managedGame(library: File, path: String?): File {
            val requested = File(path ?: throw Failure("text_file_access"))
            if (!requested.isAbsolute) throw Failure("text_file_access")
            val managed = library.canonicalFile
            val libraryParent = library.parentFile?.canonicalFile ?: throw Failure("text_file_access")
            if (managed != File(libraryParent, library.name) || !managed.isDirectory) {
                throw Failure("text_file_access")
            }
            // Older cards can retain the filesDir spelling. Accept that root and
            // its canonical equivalent, and validate each component below it.
            val prefix = listOf(library.absolutePath, managed.path).map { it + File.separator }
                .firstOrNull(requested.path::startsWith) ?: throw Failure("text_file_access")
            val parts = requested.path.removePrefix(prefix).split(File.separatorChar)
            var entry = managed
            for (part in parts) {
                if (!validDocumentName(part) || !entry.isDirectory) throw Failure("text_file_access")
                entry = File(entry, part)
                if (entry.canonicalFile != entry) throw Failure("text_file_access")
            }
            if (entry.isDirectory || (parts.size > 1 && entry.isFile)) return entry
            throw Failure("text_file_access")
        }

        internal fun copyFont(input: InputStream, output: OutputStream) {
            val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
            var total = 0
            while (true) {
                val count = input.read(buffer)
                if (count == -1) break
                if (count <= 0 || count > MAX_FONT_BYTES - total) throw Failure("text_font_invalid")
                output.write(buffer, 0, count)
                total += count
            }
            if (total == 0) throw Failure("text_font_invalid")
        }
    }

    private var detached = false

    fun choose(transfer: Boolean, result: MethodChannel.Result) {
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE)
            .setType(if (transfer) "application/json" else "*/*").addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        chooseDocument(intent) { uri ->
            if (!detached) result.success(uri?.let { mapOf("path" to it.toString()) })
        }
    }

    fun process(method: String, path: String?, runtime: String?, value: String?, result: MethodChannel.Result) {
        worker.execute {
            val reply = runCatching {
                val game = managedGame(library, path)
                fun request(argument: ByteArray): JSONObject {
                    val json = JSONObject(NativeRuntime.gameTextInLibrary(
                        game.path.toByteArray(), runtime.orEmpty().toByteArray(), method.toByteArray(), argument,
                        activity.filesDir.canonicalPath.toByteArray(),
                    ))
                    if (json.has("error")) throw Failure(json.getString("error"))
                    return json
                }
                when (method) {
                    "importGameFont" -> importFont(value) { request(it.path.toByteArray()).values() }
                    "importGameTextTransfer" -> request(readTransfer(value)).values()
                    "gameFontPreview" -> preview(game, request(ByteArray(0)).getString("path"))
                    else -> request(value.orEmpty().toByteArray()).values()
                }
            }
            activity.runOnUiThread {
                if (!detached) reply.onSuccess(result::success).onFailure {
                    result.error((it as? Failure)?.code ?: "text_file_access", null, null)
                }
            }
        }
    }

    fun detach() { detached = true }

    private fun readTransfer(source: String?): ByteArray {
        val uri = Uri.parse(source ?: throw Failure("text_transfer_invalid"))
        if (uri.scheme != ContentResolver.SCHEME_CONTENT) throw Failure("text_transfer_invalid")
        val input = activity.contentResolver.openInputStream(uri) ?: throw Failure("text_file_access")
        return input.use {
            val buffer = ByteArray(4097)
            var total = 0
            while (total < buffer.size) {
                val count = it.read(buffer, total, buffer.size - total)
                if (count == -1) return@use buffer.copyOf(total)
                if (count == 0) break
                total += count
            }
            throw Failure("text_transfer_invalid")
        }
    }

    private fun importFont(source: String?, use: (File) -> Map<String, Any?>): Map<String, Any?> {
        val uri = Uri.parse(source ?: throw Failure("text_font_invalid"))
        if (uri.scheme != ContentResolver.SCHEME_CONTENT) throw Failure("text_font_invalid")
        val resolver = activity.contentResolver
        val name = resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
            ?.use { if (it.moveToFirst()) it.getString(0) else null }
            ?.takeIf { validDocumentName(it) && it.substringAfterLast('.', "").lowercase() in setOf("ttf", "otf") }
            ?: throw Failure("text_font_invalid")
        val staging = File(activity.cacheDir, "game-font-" + UUID.randomUUID())
        if (!staging.mkdir()) throw Failure("text_file_access")
        try {
            val font = File(staging, name)
            val stream = resolver.openInputStream(uri) ?: throw Failure("text_file_access")
            stream.use { input ->
                font.outputStream().buffered().use { output -> copyFont(input, output) }
            }
            val valid = try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) Typeface.Builder(font).build() != null
                else Typeface.createFromFile(font) != null
            } catch (_: RuntimeException) {
                false
            }
            if (!valid) throw Failure("text_font_invalid")
            return use(font)
        } finally {
            staging.deleteRecursively()
        }
    }

    private fun preview(game: File, path: String): ByteArray {
        val directory = if (game.isDirectory) game else game.parentFile ?: throw Failure("text_font_missing")
        val file = File(path)
        if (!file.isAbsolute || !file.path.startsWith(directory.path + File.separator) ||
            file.canonicalFile != file || !file.isFile) throw Failure("text_font_missing")
        val size = file.length()
        if (size !in 1L..MAX_FONT_BYTES.toLong()) throw Failure("text_font_missing")
        return DataInputStream(file.inputStream().buffered()).use { input ->
            val bytes = ByteArray(size.toInt())
            input.readFully(bytes)
            if (input.read() != -1) throw Failure("text_font_missing")
            bytes
        }
    }

    private class Failure(val code: String) : IOException(code)
}
