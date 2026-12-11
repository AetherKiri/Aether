package org.github.krkr2.aether.flutter.preview

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.util.Log
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.io.IOException
import java.util.UUID
import java.util.concurrent.Executors

internal interface AndroidMediaPlayback {
    val hasActiveSession: Boolean
    fun availability(result: MethodChannel.Result)
    fun open(movie: File, progressKey: String, legacyPosition: Long, flashStorage: AndroidFlashStorage?, result: MethodChannel.Result)
    fun handle(method: String, id: Long?, arguments: Map<*, *>, result: MethodChannel.Result)
    fun setForeground(active: Boolean)
    fun dispose()
    fun forgetProgress(progressKey: String) = Unit
}

internal class AndroidMediaLibrary(
    private val activity: Activity,
    private val kind: Kind,
    private val player: AndroidMediaPlayback?,
    private val playbackBusy: () -> Boolean,
) {
    enum class Kind(
        val storage: String,
        val title: String,
        val requestFile: Int,
        val requestFolder: Int,
        val requestLegacy: Int,
        val requestLegacyBackup: Int,
        val stateMethods: Set<String>,
    ) {
        FLASH("flash", "Flash", 30573, 30574, 30576, 30577, setOf("flashState", "flashForeground", "flashInput")),
        VIDEO(
            "video", "Video", 30583, 30584, 30586, 30587,
            setOf("videoState", "videoForeground", "seekVideo", "setVideoRate", "selectVideoSubtitle"),
        );

        val openMethod = "open$title"
        val closeMethod = "close$title"
        val pauseMethod = "pause$title"
        val stateMethod = "${storage}State"
        val playbackError = "${storage}_playback_failed"
        val unsupported = "unsupported_$storage"
    }

    private data class Source(
        val id: String,
        val title: String,
        val fileName: String?,
        val originalPath: String? = null,
        val legacyProgress: Boolean = false,
        val ownedRelative: String? = null,
    )

    private data class Movie(
        val file: File,
        val progressKey: String,
        val legacyPosition: Long,
        val flashStorage: AndroidFlashStorage?,
    )
    private data class Import(val request: Int, val result: MethodChannel.Result)

    private val tag = "Aether${kind.title}Library"
    private val library = File(activity.filesDir, "${kind.storage}-sources").apply { mkdirs() }
    private val preferences = activity.getSharedPreferences("${kind.storage}_sources", Context.MODE_PRIVATE)
    private val folders = AndroidGameFolderImporter(activity, library, kind.requestFolder, includeTreeUri = true)
    private val legacy = AndroidLegacyMedia(activity.applicationContext, kind == Kind.VIDEO)
    private var checkedOwnedSources = false
    private val worker = Executors.newSingleThreadExecutor { Thread(it, tag) }
    private var pending: Import? = null
    private var disposed = false
    val hasActiveSession get() = player?.hasActiveSession == true

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        val args = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
        when (call.method) {
            "playbackAvailable" -> player?.availability(result) ?: result.success(false)
            "list" -> run(result) { list(args) }
            "importFile" -> choose(kind.requestFile, result)
            "importFolder" -> choose(kind.requestFolder, result)
            "importLegacyMedia" -> choose(kind.requestLegacy, result)
            "importLegacyMediaBackup" -> choose(kind.requestLegacyBackup, result)
            "remove" -> run(result) { remove(args) }
            kind.openMethod -> open(args, result)
            kind.closeMethod, kind.pauseMethod, in kind.stateMethods -> {
                val id = (if (call.method == kind.stateMethod || call.method == kind.closeMethod) {
                    call.arguments
                } else args["textureId"]) as? Number
                player?.handle(call.method, id?.toLong(), args, result) ?: result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun open(args: Map<*, *>, result: MethodChannel.Result) {
        if (player == null || playbackBusy()) {
            result.error(kind.playbackError, "${kind.title} playback is unavailable.", null)
            return
        }
        worker.execute {
            val movie = try {
                val source = requireSource(args["source"])
                val entry = inspect(source, requireRelative(args))
                if (entry.getBoolean("isDirectory") || isHidden(source, entry)) {
                    throw IOException("Expected an available media file")
                }
                val file = File(entry.getString("path")).canonicalFile
                val relative = entry.getString("relative")
                val ownedRelative = source.ownedRelative
                if (ownedRelative == null) {
                    if (!file.path.startsWith(library.canonicalPath + File.separator)) {
                        throw IOException("The file is outside the library")
                    }
                } else {
                    if (file != legacy.owned.resolve(joinRelative(ownedRelative, relative))) {
                        throw IOException("The file is outside the previous media source")
                    }
                    if (kind == Kind.VIDEO && legacy.owned.hasLinkedSubtitles(file)) {
                        throw IOException("The previous media source has a redirected subtitle")
                    }
                }
                val flashStorage = if (kind == Kind.FLASH && ownedRelative != null) {
                    val filesDir = activity.filesDir.canonicalFile
                    ownedFlashStorage(File(filesDir, "${library.name}/${source.id}"), relative,
                        source.fileName == null, file, filesDir)
                } else null
                val previous = if (source.legacyProgress && source.originalPath != null) {
                    currentLegacyCatalog().position(source.originalPath, relative) ?: 0
                } else 0
                Movie(file, entryKey(source, entry), previous, flashStorage)
            } catch (error: Exception) {
                Log.w(tag, "Could not open the selected file", error)
                null
            }
            activity.runOnUiThread {
                if (disposed) return@runOnUiThread
                if (movie == null || playbackBusy()) {
                    result.error(kind.playbackError, null, null)
                } else {
                    player.open(movie.file, movie.progressKey, movie.legacyPosition, movie.flashStorage, result)
                }
            }
        }
    }

    fun setForeground(value: Boolean) = player?.setForeground(value)

    fun detach() {
        disposed = true
        pending = null
        folders.detach()
        player?.dispose()
        worker.shutdown()
    }

    @Suppress("DEPRECATION")
    private fun choose(request: Int, result: MethodChannel.Result) {
        if (pending != null) {
            result.error("import_busy", activity.getString(R.string.import_busy), null)
            return
        }
        pending = Import(request, result)
        if (request == kind.requestFolder) {
            folders.choose(object : MethodChannel.Result {
                override fun success(value: Any?) {
                    val chosen = value as? Map<*, *>
                    if (chosen == null) completeImport(result, null)
                    else worker.execute {
                        try {
                            val id = File(chosen["path"] as String).name
                            publish(Source(id, chosen["title"] as String, null),
                                Uri.parse(chosen["treeUri"] as String), chosen["alreadyCopied"] == "true")
                            completeImport(result, null)
                        } catch (error: Exception) {
                            Log.w(tag, "Could not add the selected folder", error)
                            completeImport(result, "video_location_unavailable")
                        }
                    }
                }

                override fun error(code: String, message: String?, details: Any?) {
                    completeImport(result, code)
                }

                override fun notImplemented() { completeImport(result, "video_location_unavailable") }
            })
            return
        }
        try {
            val intent = if (request == kind.requestLegacy) {
                Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).addFlags(Intent.FLAG_GRANT_PREFIX_URI_PERMISSION)
            } else {
                Intent(Intent.ACTION_OPEN_DOCUMENT).setType("*/*").addCategory(Intent.CATEGORY_OPENABLE)
            }
            activity.startActivityForResult(intent.addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION), request)
        } catch (_: ActivityNotFoundException) {
            completeImport(result, "video_location_unavailable")
        }
    }

    fun onActivityResult(request: Int, result: Int, data: Intent?): Boolean {
        if (folders.onActivityResult(request, result, data)) return true
        val restoring = request == kind.requestLegacy || request == kind.requestLegacyBackup
        if (request != kind.requestFile && !restoring) return false
        val completion = pending?.takeIf { it.request == request }?.result ?: return true
        val uri = data?.data
        if (result != Activity.RESULT_OK || uri == null) {
            completeImport(completion, null, if (restoring) false else null)
        } else worker.execute {
            val failure = try {
                when (request) {
                    kind.requestLegacyBackup -> legacy.importBackup(uri)
                    kind.requestLegacy -> legacy.import(uri)
                    else -> importFile(uri)
                }
                null
            } catch (_: UnsupportedMedia) {
                kind.unsupported
            } catch (error: Exception) {
                Log.w(tag, "Could not import the selected media", error)
                if (restoring) "legacy_media_unavailable" else "video_location_unavailable"
            }
            completeImport(completion, failure, if (restoring) true else null)
        }
        return true
    }

    private fun importFile(uri: Uri) {
        val resolver = activity.contentResolver
        val name = resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        } ?: throw IOException("The chosen file has no display name")
        if (!validDocumentName(name) || name.startsWith('.') ||
            (kind == Kind.FLASH && !name.endsWith(".swf", ignoreCase = true))) {
            throw UnsupportedMedia()
        }
        val id = documentIdentity("file\u0000${uri.authority}\u0000${DocumentsContract.getDocumentId(uri)}")
        val copied = File(library, id)
        val alreadyCopied = copied.isDirectory
        val fileName = if (alreadyCopied) {
            // A document may have been renamed since import. Keep the same
            // private path for its existing media state.
            val entries = scan(copied, "", LIST) ?: throw IOException("The local copy is unavailable")
            (0 until entries.length()).asSequence().map(entries::getJSONObject)
                .firstOrNull { !it.getBoolean("isDirectory") }?.getString("fileName")
                ?: throw IOException("The local file is unavailable")
        } else {
            val staging = File(library, ".${kind.storage}-${UUID.randomUUID()}")
            if (!staging.mkdir()) throw IOException("Could not stage the media file")
            try {
                val movie = File(staging, name)
                // Video catalog matching checks the extension. Reject an
                // unsupported choice before reading its contents.
                if (kind == Kind.VIDEO &&
                    (!movie.createNewFile() || scan(movie, "", INSPECT)?.length() != 1)) {
                    throw UnsupportedMedia()
                }
                val input = resolver.openInputStream(uri) ?: throw IOException("Could not read the file")
                input.use { source -> movie.outputStream().use { source.copyTo(it) } }
                if (scan(movie, "", INSPECT)?.length() != 1) throw UnsupportedMedia()
                if (!staging.renameTo(copied)) throw IOException("Could not publish the media file")
            } finally {
                staging.deleteRecursively()
            }
            name
        }
        val source = Source(id, name, fileName)
        if (scan(root(source), "", INSPECT)?.length() != 1) throw IOException("The local file is unavailable")
        publish(source, uri, alreadyCopied)
    }

    private fun currentLegacyCatalog(): LegacyMediaCatalog =
        legacy.catalog(preferences.getString(LEGACY_CATALOG, null))

    private fun publish(source: Source, uri: Uri, alreadyCopied: Boolean) {
        val directory = source.fileName == null
        val originalPath = legacy.sourcePath(uri, directory)
        // An older Flutter copy with no stored position may have been completed
        // before its progress store recorded explicit clears.
        val allowProgress = kind == Kind.VIDEO && !preferences.getBoolean(REMOVED + source.id, false) &&
            (source(source.id)?.legacyProgress ?: !alreadyCopied)
        val value = JSONObject().put("title", source.title).put("fileName", source.fileName ?: JSONObject.NULL)
            .put("originalPath", originalPath ?: JSONObject.NULL).put("legacyProgress", allowProgress)
        val editor = preferences.edit().putString(source.id, value.toString())
        val prefix = "$HIDDEN${source.id}/"
        val localHidden = preferences.all.keys.filter { it.startsWith(prefix) }.toSet()
        localHidden.forEach { editor.remove(it) }
        if (originalPath != null && !preferences.getBoolean(LEGACY_HIDDEN_CHECKED + source.id, false)) {
            val hidden = currentLegacyCatalog().hiddenEntries(originalPath, directory).toList()
            for ((relative, modified) in hidden) {
                val key = prefix + relative
                if (key in localHidden || legacy.originalModified(uri, directory, relative) != modified) continue
                val copied = scan(root(source), relative, INSPECT)?.optJSONObject(0)
                if (copied != null && !copied.getBoolean("isDirectory")) {
                    editor.putLong(key, copied.getLong("modified"))
                }
            }
            if (hidden.isNotEmpty()) editor.putBoolean(LEGACY_HIDDEN_CHECKED + source.id, true)
        }
        if (!editor.commit()) throw IOException("Could not update media sources")
    }

    private fun remove(args: Map<*, *>): Any? {
        val source = requireSource(args["source"])
        val relative = requireRelative(args)
        val editor = preferences.edit()
        val progressKey = if (relative.isEmpty()) {
            editor.remove(source.id).putBoolean(REMOVED + source.id, true)
            if (source.fileName != null) "${source.id}/" else null
        } else {
            val entry = inspect(source, relative)
            if (entry.getBoolean("isDirectory")) throw IOException("Expected a media file")
            val key = entryKey(source, entry)
            editor.putLong(HIDDEN + key, entry.getLong("modified"))
            key
        }
        if (!editor.commit()) throw IOException("Could not update media sources")
        if (progressKey != null) player?.forgetProgress(progressKey)
        return null
    }

    private fun requireRelative(args: Map<*, *>): String =
        args["relative"] as? String ?: throw IOException("Missing media location")

    private fun requireSource(id: Any?): Source =
        source(id) ?: throw IOException("Unknown media source")

    private fun source(id: Any?): Source? {
        if (id !is String || !IDENTITY.matches(id)) return null
        val data = preferences.getString(id, null)?.let(::JSONObject) ?: return null
        return Source(id, data.getString("title"), data.opt("fileName") as? String,
            data.opt("originalPath") as? String, data.optBoolean("legacyProgress"), data.opt("ownedRelative") as? String)
    }

    private fun root(source: Source): File {
        val directory = File(library, source.id)
        return source.fileName?.let { File(directory, it) } ?: directory
    }

    private fun scan(root: File, relative: String, query: Int): JSONArray? {
        val path = root.absolutePath.toByteArray()
        val child = relative.toByteArray()
        return when (kind) {
            Kind.FLASH -> NativeRuntime.flashCatalog(path, child, query)
            Kind.VIDEO -> NativeVideo.catalog(path, child, query)?.toString(Charsets.UTF_8)
        }?.let(::JSONArray)
    }

    private fun attachOwnedSources() {
        if (checkedOwnedSources) return
        val sources = legacy.ownedCatalog()?.sources.orEmpty()
        val editor = preferences.edit()
        var added = false
        for ((originalPath, directory) in sources) {
            val relative = legacy.owned.relative(originalPath) ?: continue
            val id = documentIdentity("godot-local\u0000$relative")
            if (preferences.contains(id) || preferences.getBoolean(REMOVED + id, false)) continue
            val root = legacy.owned.resolve(relative) ?: continue
            val entry = scan(root, "", INSPECT)?.optJSONObject(0) ?: continue
            if (entry.getBoolean("isDirectory") != directory) continue
            val stored = JSONObject().put("title", root.name)
                .put("fileName", if (directory) JSONObject.NULL else root.name)
                .put("originalPath", originalPath).put("legacyProgress", kind == Kind.VIDEO)
                .put("ownedRelative", relative)
            editor.putString(id, stored.toString())
            added = true
        }
        if (added && !editor.commit()) throw IOException("Could not attach the previous media sources")
        checkedOwnedSources = true
    }

    private fun joinRelative(parent: String, child: String): String = if (child.isEmpty()) parent else "$parent/$child"

    private fun scan(source: Source, relative: String, query: Int): JSONArray? {
        val owned = source.ownedRelative ?: return scan(root(source), relative, query)
        if (relative.isNotEmpty() && relative.split('/').any { !validDocumentName(it) }) return null
        val root = legacy.owned.resolve(owned) ?: return null
        val selected = legacy.owned.resolve(joinRelative(owned, relative)) ?: return null
        if (query == INSPECT) return scan(root, relative, INSPECT)
        if (!selected.isDirectory) return null
        // Inspect entries individually so Flash detection cannot read linked files.
        val entries = JSONArray()
        val pendingDirectories = ArrayDeque<String>()
        pendingDirectories.addLast(relative)
        while (pendingDirectories.isNotEmpty()) {
            val parent = pendingDirectories.removeLast()
            val directory = legacy.owned.resolve(joinRelative(owned, parent)) ?: continue
            val children = directory.list() ?: if (parent == relative) return null else continue
            for (name in children) {
                if (!validDocumentName(name) || name.startsWith('.')) continue
                val child = if (parent.isEmpty()) name else "$parent/$name"
                val local = legacy.owned.resolve(joinRelative(owned, child)) ?: continue
                if (!local.isDirectory || parent == relative) {
                    scan(root, child, INSPECT)?.optJSONObject(0)?.let(entries::put)
                }
                if (query == SEARCH && local.isDirectory) pendingDirectories.addLast(child)
            }
        }
        return entries
    }

    private fun inspect(source: Source, relative: String): JSONObject =
        scan(source, relative, INSPECT)?.optJSONObject(0) ?: throw IOException("The file is unavailable")

    private fun entryKey(source: Source, entry: JSONObject): String =
        "${source.id}/${entry.getString("relative")}"

    private fun isHidden(source: Source, entry: JSONObject): Boolean {
        if (!entry.has("modified")) return false
        val key = HIDDEN + entryKey(source, entry)
        val modified = entry.getLong("modified")
        if (preferences.contains(key)) {
            val hiddenAt = preferences.getLong(key, Long.MIN_VALUE)
            if (hiddenAt == modified) return true
            if (hiddenAt != Long.MIN_VALUE) preferences.edit().putLong(key, Long.MIN_VALUE).apply()
            return false
        }
        val path = source.originalPath ?: return false
        if (source.ownedRelative == null) return false
        val hiddenAt = legacy.ownedCatalog()?.hidden?.get(joinRelative(path, entry.getString("relative"))) ?: return false
        val matches = hiddenAt == modified
        preferences.edit().putLong(key, if (matches) hiddenAt else Long.MIN_VALUE).apply()
        return matches
    }

    private fun list(args: Map<*, *>): List<Map<String, Any>> {
        val query = (args["query"] as? String).orEmpty().trim()
        val words = if (query.isEmpty()) emptyList() else query.split(WHITESPACE)
        val rows = mutableListOf<Map<String, Any>>()
        fun add(source: Source, entries: JSONArray, isSourceRoot: Boolean) {
            for (i in 0 until entries.length()) {
                val entry = entries.getJSONObject(i)
                val directory = entry.getBoolean("isDirectory")
                if (isHidden(source, entry)) continue
                val name = if (isSourceRoot && directory) source.title else entry.getString("name")
                val fileName = if (isSourceRoot && directory) source.title else entry.getString("fileName")
                val matches = when (kind) {
                    Kind.FLASH -> name.contains(query, ignoreCase = true) || fileName.contains(query, ignoreCase = true)
                    Kind.VIDEO -> words.all { fileName.contains(it, ignoreCase = true) }
                }
                if (!matches) continue
                rows += mapOf(
                    "source" to source.id, "relative" to entry.getString("relative"),
                    "name" to name, "fileName" to fileName, "isDirectory" to directory,
                    "removable" to (isSourceRoot || !directory),
                )
            }
        }
        val id = args["source"]
        if (id != null) {
            val source = requireSource(id)
            val mode = if (query.isEmpty()) LIST else SEARCH
            val entries = scan(source, (args["relative"] as? String).orEmpty(), mode)
                ?: throw IOException("Could not open the folder")
            add(source, entries, false)
        } else {
            attachOwnedSources()
            for (source in preferences.all.keys.mapNotNull(::source)) {
                scan(source, "", INSPECT)?.let { add(source, it, true) }
                if (query.isNotEmpty() && source.fileName == null) scan(source, "", SEARCH)?.let { add(source, it, false) }
            }
        }
        return rows.sortedWith(compareBy({ it["isDirectory"] != true }, { (it["name"] as String).lowercase() }))
    }

    private fun run(result: MethodChannel.Result, work: () -> Any?) {
        worker.execute {
            try {
                val value = work()
                activity.runOnUiThread { if (!disposed) result.success(value) }
            } catch (error: Exception) {
                Log.w(tag, "Could not update the media library", error)
                activity.runOnUiThread { if (!disposed) result.error("video_location_unavailable", null, null) }
            }
        }
    }

    private fun completeImport(result: MethodChannel.Result, failure: String?, restored: Boolean? = null) {
        activity.runOnUiThread {
            if (pending?.result !== result) return@runOnUiThread
            pending = null
            if (failure == null) result.success(restored) else result.error(failure, null, null)
        }
    }

    private class UnsupportedMedia : IOException()

    private companion object {
        const val INSPECT = 0
        const val LIST = 1
        const val SEARCH = 2
        const val HIDDEN = "hidden/"
        const val LEGACY_CATALOG = "legacy-media-catalog"
        const val LEGACY_HIDDEN_CHECKED = "legacy-hidden-checked/"
        const val REMOVED = "removed/"
        val IDENTITY = Regex("[0-9a-f]{64}")
        val WHITESPACE = Regex("\\s+")
    }
}
