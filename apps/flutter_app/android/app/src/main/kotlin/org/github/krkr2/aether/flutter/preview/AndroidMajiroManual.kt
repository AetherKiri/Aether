package org.github.krkr2.aether.flutter.preview

import java.io.File
import java.util.UUID

internal object AndroidMajiroManual {
    private val mimeTypes = mapOf(
        "txt" to "text/plain",
        "htm" to "text/html",
        "html" to "text/html",
        "pdf" to "application/pdf",
        "rtf" to "application/rtf",
        "hlp" to "application/winhlp",
        "chm" to "application/vnd.ms-htmlhelp",
    )

    class Staged(val file: File, val mime: String) {
        fun discard() {
            file.delete()
            file.parentFile?.delete()
        }
    }

    fun stage(cache: File, game: File, argument: String): Staged? = runCatching {
        val requested = File(argument)
        if (!requested.isAbsolute || requested.extension.lowercase() !in mimeTypes) return@runCatching null
        val source = requested.canonicalFile
        if (!source.path.startsWith(game.canonicalPath + File.separator) || !source.isFile) return@runCatching null
        val mime = mimeTypes[source.extension.lowercase()] ?: return@runCatching null

        val root = File(cache.canonicalFile, "majiro-manuals")
        if ((!root.mkdirs() && !root.isDirectory) || root.canonicalFile != root) return@runCatching null
        // A viewer may keep its read grant while the runtime is closed.
        val cutoff = System.currentTimeMillis() - 24 * 60 * 60 * 1000L
        root.listFiles()?.filter { it.lastModified() < cutoff && it.canonicalFile == it }
            ?.forEach { it.deleteRecursively() }

        val directory = File(root, UUID.randomUUID().toString())
        if (!directory.mkdir()) return@runCatching null
        val staged = Staged(File(directory, source.name), mime)
        if (runCatching { source.copyTo(staged.file) }.isSuccess) staged else {
            staged.discard()
            null
        }
    }.getOrNull()
}
