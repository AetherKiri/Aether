package org.github.krkr2.aether.flutter.preview

import android.content.ContentResolver
import android.content.Context
import android.net.Uri
import android.os.Environment
import android.provider.DocumentsContract
import android.provider.DocumentsContract.Document
import android.system.Os
import android.system.OsConstants
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.IOException
import java.io.InputStream
import kotlin.math.roundToLong

internal class AndroidLegacyMedia(context: Context, video: Boolean) {
    private val files = context.filesDir
    val owned = AndroidOwnedLegacyMedia(files, File("/data/data/${context.packageName}/files"))
    private val resolver = context.contentResolver
    private val paths = AndroidLegacyMediaPaths(Environment.getExternalStorageDirectory().absolutePath)
    private val records = if (video) LegacyMediaRecords.VIDEO else LegacyMediaRecords.FLASH
    private val backups = context.getSharedPreferences("aether_legacy_media_backup", Context.MODE_PRIVATE)
    private var catalogInput: String? = null
    private var cachedCatalog: LegacyMediaCatalog? = null
    private val ownCatalog by lazy {
        runCatching {
            readCatalog { name ->
                val file = File(files, name)
                if (file.canonicalFile == File(files.canonicalFile, name) &&
                    file.exists() && OsConstants.S_ISREG(Os.lstat(file.path).st_mode)
                ) file.inputStream() else null
            }
        }.getOrElse {
            Log.w("AetherMediaMigration", "Could not read the previous media library", it)
            null
        }
    }

    fun ownedCatalog(): LegacyMediaCatalog? = ownCatalog

    fun catalog(previousFolder: String?): LegacyMediaCatalog {
        val selected = backups.getString(records.name, null) ?: previousFolder
        cachedCatalog?.let { if (selected == catalogInput) return it }
        val imported = selected?.let { LegacyMediaCatalog.decode(JSONObject(it)) } ?: LegacyMediaCatalog()
        return (ownCatalog?.mergeMissing(imported) ?: imported).also {
            cachedCatalog = it
            catalogInput = selected
        }
    }

    fun import(tree: Uri) {
        if (tree.scheme != ContentResolver.SCHEME_CONTENT || !DocumentsContract.isTreeUri(tree)) {
            throw IOException("Expected a document tree")
        }
        val treeId = DocumentsContract.getTreeDocumentId(tree)
        val documents = mutableMapOf<String, Uri>()
        val children = DocumentsContract.buildChildDocumentsUriUsingTree(tree, treeId)
        val projection = arrayOf(Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME, Document.COLUMN_MIME_TYPE)
        resolver.query(children, projection, null, null, null)?.use { cursor ->
            val idColumn = cursor.getColumnIndexOrThrow(Document.COLUMN_DOCUMENT_ID)
            val nameColumn = cursor.getColumnIndexOrThrow(Document.COLUMN_DISPLAY_NAME)
            val mimeColumn = cursor.getColumnIndexOrThrow(Document.COLUMN_MIME_TYPE)
            while (cursor.moveToNext()) {
                val name = cursor.getString(nameColumn)
                if (name !in records.names || cursor.getString(mimeColumn) == Document.MIME_TYPE_DIR) continue
                val document = DocumentsContract.buildDocumentUriUsingTree(tree, cursor.getString(idColumn))
                if (documents.put(name, document) != null) throw IOException("Duplicate media metadata")
            }
        } ?: throw IOException("Could not read the selected folder")
        val catalog = readCatalog { name ->
            documents[name]?.let { resolver.openInputStream(it) ?: throw IOException("Could not read media metadata") }
        } ?: throw IOException("The folder contains no legacy media metadata")
        store(mapOf(records to catalog))
    }

    fun importBackup(uri: Uri) {
        if (uri.scheme != ContentResolver.SCHEME_CONTENT) throw IOException("Expected a backup document")
        val text = resolver.openInputStream(uri)?.use { readMetadata(it, MAX_BACKUP_BYTES) }
            ?: throw IOException("Could not read the media backup")
        val catalogs = LegacyMediaRecords.parseBackup(JSONObject(text), paths)
        if (catalogs.isEmpty()) throw IOException("The backup contains no supported media records")
        store(catalogs)
    }

    private fun store(catalogs: Map<LegacyMediaRecords, LegacyMediaCatalog>) {
        val editor = backups.edit()
        for ((kind, catalog) in catalogs) editor.putString(kind.name, catalog.encode().toString())
        if (!editor.commit()) throw IOException("Could not store the previous media library")
    }

    fun sourcePath(uri: Uri, directory: Boolean): String? = runCatching {
        if (uri.scheme != ContentResolver.SCHEME_CONTENT) return null
        val id = if (directory) DocumentsContract.getTreeDocumentId(uri) else DocumentsContract.getDocumentId(uri)
        paths.documentPath(uri.authority, id)
    }.getOrNull()

    fun originalModified(uri: Uri, directory: Boolean, relative: String): Long? = runCatching {
        val document = if (directory) {
            if (uri.authority != AndroidLegacyMediaPaths.EXTERNAL_STORAGE || !validRelativeMediaPath(relative)) return null
            val rootId = DocumentsContract.getTreeDocumentId(uri)
            val childId = if (rootId.endsWith(':')) rootId + relative else "$rootId/$relative"
            DocumentsContract.buildDocumentUriUsingTree(uri, childId)
        } else uri
        val projection = arrayOf(Document.COLUMN_LAST_MODIFIED, Document.COLUMN_MIME_TYPE)
        resolver.query(document, projection, null, null, null)?.use { cursor ->
            val modified = cursor.getColumnIndex(Document.COLUMN_LAST_MODIFIED)
            val mime = cursor.getColumnIndex(Document.COLUMN_MIME_TYPE)
            if (modified >= 0 && mime >= 0 && cursor.moveToFirst() && !cursor.isNull(modified) &&
                cursor.getString(mime) != Document.MIME_TYPE_DIR
            ) cursor.getLong(modified).takeIf { it >= 1000 }?.div(1000) else null
        }
    }.getOrNull()

    private fun readCatalog(open: (String) -> InputStream?): LegacyMediaCatalog? {
        val sources = open(records.sources)?.use { JSONArray(readMetadata(it, MAX_RECORD_BYTES)) }
        val hidden = open(records.hidden)?.use { JSONObject(readMetadata(it, MAX_RECORD_BYTES)) }
        val progress = records.progress?.let { name ->
            open(name)?.use { JSONObject(readMetadata(it, MAX_RECORD_BYTES)) }
        }
        return records.parse(sources, hidden, progress, paths)
    }

    private fun readMetadata(input: InputStream, limit: Int): String {
        val bytes = ByteArrayOutputStream()
        val buffer = ByteArray(8192)
        while (true) {
            val count = input.read(buffer)
            if (count < 0) return bytes.toString(Charsets.UTF_8.name())
            if (bytes.size() + count > limit) throw IOException("Media metadata is too large")
            bytes.write(buffer, 0, count)
        }
    }

    private companion object {
        const val MAX_RECORD_BYTES = 4 * 1024 * 1024
        const val MAX_BACKUP_BYTES = 32 * 1024 * 1024
    }
}

internal enum class LegacyMediaRecords(val sources: String, val hidden: String, val progress: String? = null) {
    VIDEO("aetherkiri_videos.json", "aetherkiri_hidden_videos.json", "aetherkiri_video_progress.json"),
    FLASH("aether_flash.json", "aether_flash_hidden.json");

    val names = listOfNotNull(sources, hidden, progress)

    fun parse(
        sources: JSONArray?,
        hidden: JSONObject?,
        progress: JSONObject?,
        paths: AndroidLegacyMediaPaths,
    ): LegacyMediaCatalog? {
        if (sources == null && hidden == null && progress == null) return null
        return LegacyMediaCatalog.parse(sources, hidden, progress, paths)
    }

    companion object {
        fun parseBackup(backup: JSONObject, paths: AndroidLegacyMediaPaths): Map<LegacyMediaRecords, LegacyMediaCatalog> {
            val version = backup.opt("version") as? Number ?: return emptyMap()
            if (backup.opt("format") != "aether.godot-media" || version.toDouble() != 1.0) return emptyMap()
            val contents = backup.optJSONObject("records") ?: return emptyMap()
            return entries.mapNotNull { kind ->
                kind.parse(contents.optJSONArray(kind.sources), contents.optJSONObject(kind.hidden),
                    kind.progress?.let(contents::optJSONObject), paths)?.let { kind to it }
            }.toMap()
        }
    }
}

internal data class LegacyMediaCatalog(
    val sources: Map<String, Boolean> = emptyMap(),
    val hidden: Map<String, Long> = emptyMap(),
    val progress: Map<String, Long> = emptyMap(),
) {
    private fun covers(path: String): Boolean {
        if (sources.isEmpty() || sources.containsKey(path)) return true
        var parent = path.substringBeforeLast('/', "")
        while (parent.isNotEmpty()) {
            if (sources[parent] == true) return true
            parent = parent.substringBeforeLast('/', "")
        }
        return false
    }

    fun position(root: String, relative: String): Long? {
        val path = root.trimEnd('/') + if (relative.isEmpty()) "" else "/$relative"
        return progress[path]
    }

    fun hiddenEntries(root: String, directory: Boolean): Sequence<Pair<String, Long>> {
        val prefix = "$root/"
        return hidden.asSequence().mapNotNull { (path, modified) ->
            when {
                !directory && path == root && covers(path) -> "" to modified
                directory && path.startsWith(prefix) && covers(path) -> path.removePrefix(prefix) to modified
                else -> null
            }
        }
    }

    fun mergeMissing(other: LegacyMediaCatalog) =
        LegacyMediaCatalog(other.sources + sources, other.hidden + hidden, other.progress + progress)

    fun encode(): JSONObject = JSONObject()
        .put("sources", JSONObject(sources))
        .put("hidden", JSONObject(hidden))
        .put("progress", JSONObject(progress))

    companion object {
        fun parse(
            sources: JSONArray?,
            hidden: JSONObject?,
            progress: JSONObject?,
            paths: AndroidLegacyMediaPaths,
        ): LegacyMediaCatalog {
            val roots = buildMap {
                for (i in 0 until (sources?.length() ?: 0)) {
                    val record = sources?.optJSONObject(i) ?: continue
                    val path = (record.opt("path") as? String)?.let(paths::normalize) ?: continue
                    put(path, record.opt("isDirectory") == true)
                }
            }
            return LegacyMediaCatalog(
                roots,
                normalizeEntries(hidden, paths) { value ->
                    val stamp = value as? Number ?: return@normalizeEntries null
                    val seconds = stamp.toLong()
                    seconds.takeIf { it > 0 && stamp.toDouble() == it.toDouble() }
                },
                normalizeEntries(progress, paths) { value ->
                    val record = value as? JSONObject ?: return@normalizeEntries null
                    val seconds = (record.opt("position") as? Number)?.toDouble() ?: return@normalizeEntries null
                    val duration = (record.opt("duration") as? Number)?.toDouble() ?: 0.0
                    if (!seconds.isFinite() || !duration.isFinite() || seconds <= 2 ||
                        seconds >= Long.MAX_VALUE / 1000.0 || duration < 0 ||
                        (duration > 0 && duration - seconds < 15)
                    ) null else (seconds * 1000).roundToLong()
                },
            )
        }

        private fun normalizeEntries(
            data: JSONObject?,
            paths: AndroidLegacyMediaPaths,
            parse: (Any?) -> Long?,
        ): Map<String, Long> {
            if (data == null) return emptyMap()
            val entries = mutableMapOf<String, Long>()
            val ambiguous = mutableSetOf<String>()
            for (original in data.keys()) {
                val path = paths.normalize(original) ?: continue
                val value = parse(data.opt(original)) ?: continue
                if (path in ambiguous) continue
                val previous = entries.put(path, value)
                if (previous != null && previous != value) {
                    entries.remove(path)
                    ambiguous.add(path)
                }
            }
            return entries
        }

        fun decode(value: JSONObject): LegacyMediaCatalog {
            val sources = value.getJSONObject("sources")
            val hidden = value.getJSONObject("hidden")
            val progress = value.getJSONObject("progress")
            return LegacyMediaCatalog(
                sources.keys().asSequence().associateWith(sources::getBoolean),
                hidden.keys().asSequence().associateWith(hidden::getLong),
                progress.keys().asSequence().associateWith(progress::getLong),
            )
        }
    }
}

internal class AndroidLegacyMediaPaths(private val primary: String) {
    fun normalize(path: String): String? {
        if (!path.startsWith('/')) return null
        val withoutSlash = path.trimEnd('/')
        if (!validRelativeMediaPath(withoutSlash.removePrefix("/"))) return null
        for (alias in PRIMARY_ALIASES) {
            if (withoutSlash == alias || withoutSlash.startsWith("$alias/")) {
                return primary + withoutSlash.removePrefix(alias)
            }
        }
        return withoutSlash
    }

    fun documentPath(authority: String?, id: String): String? {
        if (authority == DOWNLOADS && id.startsWith("raw:")) {
            return normalize(id.removePrefix("raw:"))
        }
        if (authority != EXTERNAL_STORAGE) return null
        val volume = id.substringBefore(':', "")
        val relative = id.substringAfter(':', "")
        val root = when {
            volume == "primary" -> primary
            volume == "home" -> "$primary/Documents"
            VOLUME_ID.matches(volume) -> "/storage/$volume"
            else -> return null
        }
        return normalize(if (relative.isEmpty()) root else "$root/$relative")
    }

    companion object {
        const val EXTERNAL_STORAGE = "com.android.externalstorage.documents"
        private const val DOWNLOADS = "com.android.providers.downloads.documents"
        private val PRIMARY_ALIASES = listOf("/storage/self/primary", "/mnt/sdcard", "/sdcard")
        private val VOLUME_ID = Regex("[a-fA-F0-9]{4}-[a-fA-F0-9]{4}")
    }
}

private fun validRelativeMediaPath(path: String): Boolean =
    path.length <= 4096 && path.split('/').all(::validDocumentName)

internal class AndroidOwnedLegacyMedia(private val root: File, private val oldAlias: File) {
    private val canonicalRoot by lazy { root.canonicalFile }

    fun relative(path: String): String? = runCatching {
        val roots = listOf(root.absoluteFile, canonicalRoot) +
            listOfNotNull(oldAlias.takeIf { it.canonicalFile == canonicalRoot })
        roots.firstNotNullOfOrNull { base ->
            val prefix = base.path + File.separator
            path.takeIf { it.startsWith(prefix) }?.removePrefix(prefix)?.takeIf { resolve(it) != null }
        }
    }.getOrNull()

    fun resolve(relative: String): File? = runCatching {
        if (!validRelativeMediaPath(relative) || relative.split('/').any { it.startsWith('.') } ||
            relative.substringBefore('/') in FLUTTER_MEDIA_ROOTS
        ) return null
        val file = File(canonicalRoot, relative)
        file.takeIf { it.canonicalFile == it && (it.isFile || it.isDirectory) }
    }.getOrNull()

    fun hasLinkedSubtitles(movie: File): Boolean {
        val stem = movie.nameWithoutExtension
        return movie.parentFile?.listFiles().orEmpty().any { sidecar ->
            sidecar.extension.lowercase() in SUBTITLE_EXTENSIONS &&
                (sidecar.nameWithoutExtension == stem || sidecar.nameWithoutExtension.startsWith("$stem.")) &&
                sidecar.isFile && sidecar.canonicalFile != sidecar
        }
    }

    private companion object {
        val FLUTTER_MEDIA_ROOTS = setOf("video-sources", "flash-sources")
        val SUBTITLE_EXTENSIONS = setOf("srt", "vtt", "ass", "ssa")
    }
}
