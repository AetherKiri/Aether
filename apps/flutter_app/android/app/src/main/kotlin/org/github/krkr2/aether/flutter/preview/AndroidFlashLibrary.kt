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

internal class AndroidFlashLibrary(
    private val activity: Activity,
    private val player: AndroidFlashPlayback?,
    private val gameIsOpen: () -> Boolean,
) {
    private data class Source(val id: String, val title: String, val fileName: String?)

    private val library = File(activity.filesDir, "flash-sources").apply { mkdirs() }
    private val preferences = activity.getSharedPreferences("flash_sources", Context.MODE_PRIVATE)
    private val folders = AndroidGameFolderImporter(activity, library, REQUEST_FOLDER)
    private val worker = Executors.newSingleThreadExecutor { Thread(it, "AetherFlashLibrary") }
    private var pending: MethodChannel.Result? = null
    private var disposed = false
    val hasActiveSession get() = player?.hasActiveSession == true

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        val args = call.arguments as? Map<*, *> ?: emptyMap<Any, Any>()
        when (call.method) {
            "playbackAvailable" -> player?.availability(result) ?: result.success(false)
            "list" -> run(result) { list(args) }
            "importFile", "importFolder" -> choose(call.method == "importFolder", result)
            "remove" -> run(result) {
                if (args["relative"] != "") throw IOException("Expected a registered Flash source")
                val source = source(args["source"]) ?: throw IOException("Unknown Flash source")
                if (!preferences.edit().remove(source.id).commit()) throw IOException("Could not update Flash sources")
                null
            }
            "openFlash" -> {
                if (player == null || gameIsOpen()) {
                    result.error("flash_playback_failed", "Flash playback is unavailable.", null)
                    return
                }
                worker.execute {
                    val movie = try {
                        val source = source(args["source"]) ?: throw IOException("Unknown Flash source")
                        val relative = args["relative"] as? String ?: throw IOException("Missing location")
                        val row = scan(root(source), relative, INSPECT)?.optJSONObject(0)
                            ?: throw IOException("The Flash file is unavailable")
                        if (row.getBoolean("isDirectory")) throw IOException("Expected a Flash file")
                        File(row.getString("path")).canonicalFile.takeIf {
                            it.path.startsWith(library.canonicalPath + File.separator)
                        } ?: throw IOException("The Flash file is outside the library")
                    } catch (_: Exception) {
                        null
                    }
                    activity.runOnUiThread {
                        if (disposed) return@runOnUiThread
                        if (movie == null || gameIsOpen()) {
                            result.error("flash_playback_failed", "Could not open this Flash game.", null)
                        } else {
                            player.open(movie, File(movie.parentFile, "savedata/flash"), result)
                        }
                    }
                }
            }
            "flashState", "closeFlash", "pauseFlash", "flashForeground", "flashInput" -> {
                val id = (if (call.method in setOf("flashState", "closeFlash")) call.arguments else args["textureId"]) as? Number
                player?.handle(call.method, id?.toLong(), args, result) ?: result.success(null)
            }
            else -> result.notImplemented()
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
    private fun choose(directory: Boolean, result: MethodChannel.Result) {
        if (pending != null) {
            result.error("import_busy", activity.getString(R.string.import_busy), null)
            return
        }
        pending = result
        if (directory) {
            folders.choose(object : MethodChannel.Result {
                override fun success(value: Any?) {
                    val chosen = value as? Map<*, *>
                    if (chosen == null) completeImport(result, null)
                    else worker.execute {
                        try {
                            val id = File(chosen["path"] as String).name
                            publish(Source(id, chosen["title"] as String, null))
                            completeImport(result, null)
                        } catch (error: Exception) {
                            Log.w("AetherFlash", "Could not add the Flash folder", error)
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
            activity.startActivityForResult(
                Intent(Intent.ACTION_OPEN_DOCUMENT).setType("*/*")
                    .addCategory(Intent.CATEGORY_OPENABLE).addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION),
                REQUEST_FILE,
            )
        } catch (_: ActivityNotFoundException) {
            completeImport(result, "video_location_unavailable")
        }
    }

    fun onActivityResult(request: Int, result: Int, data: Intent?): Boolean {
        if (folders.onActivityResult(request, result, data)) return true
        if (request != REQUEST_FILE) return false
        val completion = pending ?: return true
        val uri = data?.data
        if (result != Activity.RESULT_OK || uri == null) completeImport(completion, null)
        else worker.execute {
            val failure = try {
                importFile(uri)
                null
            } catch (_: UnsupportedFlash) {
                "unsupported_flash"
            } catch (error: Exception) {
                Log.w("AetherFlash", "Could not copy the selected Flash file", error)
                "video_location_unavailable"
            }
            completeImport(completion, failure)
        }
        return true
    }

    private fun importFile(uri: Uri) {
        val resolver = activity.contentResolver
        val name = resolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        } ?: throw IOException("The chosen file has no display name")
        if (!validDocumentName(name) || name.startsWith('.') || !name.endsWith(".swf", ignoreCase = true)) {
            throw UnsupportedFlash()
        }
        val id = documentIdentity("file\u0000${uri.authority}\u0000${DocumentsContract.getDocumentId(uri)}")
        val copied = File(library, id)
        val fileName = if (copied.isDirectory) {
            // A document may have been renamed since import. Reuse the
            // existing movie path so its SharedObjects keep their identity.
            val entries = scan(copied, "", LIST) ?: throw IOException("The local Flash copy is unavailable")
            (0 until entries.length()).asSequence().map(entries::getJSONObject)
                .firstOrNull { !it.getBoolean("isDirectory") }?.getString("fileName")
                ?: throw IOException("The local Flash file is unavailable")
        } else {
            val staging = File(library, ".flash-${UUID.randomUUID()}")
            if (!staging.mkdir()) throw IOException("Could not start importing the Flash file")
            try {
                val movie = File(staging, name)
                val input = resolver.openInputStream(uri) ?: throw IOException("Could not read the Flash file")
                input.use { source -> movie.outputStream().use { source.copyTo(it) } }
                if (scan(movie, "", INSPECT)?.length() != 1) throw UnsupportedFlash()
                if (!staging.renameTo(copied)) throw IOException("Could not publish the Flash file")
            } finally {
                staging.deleteRecursively()
            }
            name
        }
        val source = Source(id, name, fileName)
        if (scan(root(source), "", INSPECT)?.length() != 1) throw IOException("The local Flash file is unavailable")
        publish(source)
    }

    private fun publish(source: Source) {
        val value = JSONObject().put("title", source.title).put("fileName", source.fileName ?: JSONObject.NULL)
        if (!preferences.edit().putString(source.id, value.toString()).commit()) {
            throw IOException("Could not update Flash sources")
        }
    }

    private fun source(id: Any?): Source? {
        if (id !is String || !IDENTITY.matches(id)) return null
        val data = preferences.getString(id, null)?.let(::JSONObject) ?: return null
        return Source(id, data.getString("title"), if (data.isNull("fileName")) null else data.getString("fileName"))
    }

    private fun root(source: Source): File {
        val directory = File(library, source.id)
        return source.fileName?.let { File(directory, it) } ?: directory
    }

    private fun scan(root: File, relative: String, query: Int): JSONArray? = NativeRuntime.flashCatalog(
        root.absolutePath.toByteArray(), relative.toByteArray(), query,
    )?.let(::JSONArray)

    private fun list(args: Map<*, *>): List<Map<String, Any>> {
        val query = (args["query"] as? String).orEmpty().trim()
        val rows = mutableListOf<Map<String, Any>>()
        fun add(source: Source, entries: JSONArray, isSourceRoot: Boolean) {
            for (i in 0 until entries.length()) {
                val entry = entries.getJSONObject(i)
                val directory = entry.getBoolean("isDirectory")
                val name = if (isSourceRoot && directory) source.title else entry.getString("name")
                val fileName = if (isSourceRoot && directory) source.title else entry.getString("fileName")
                if (query.isNotEmpty() && !name.contains(query, ignoreCase = true) && !fileName.contains(query, ignoreCase = true)) {
                    continue
                }
                rows += mapOf(
                    "source" to source.id, "relative" to entry.getString("relative"),
                    "name" to name, "fileName" to fileName, "isDirectory" to directory,
                    "removable" to isSourceRoot,
                )
            }
        }
        val id = args["source"]
        if (id != null) {
            val source = source(id) ?: throw IOException("Unknown Flash source")
            val mode = if (query.isEmpty()) LIST else SEARCH
            val entries = scan(root(source), (args["relative"] as? String).orEmpty(), mode)
                ?: throw IOException("Could not open the Flash folder")
            add(source, entries, false)
        } else {
            for (source in preferences.all.keys.mapNotNull(::source)) {
                val path = root(source)
                scan(path, "", INSPECT)?.let { add(source, it, true) }
                if (query.isNotEmpty() && source.fileName == null) scan(path, "", SEARCH)?.let { add(source, it, false) }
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
                Log.w("AetherFlash", "Could not read the Flash library", error)
                activity.runOnUiThread { if (!disposed) result.error("video_location_unavailable", null, null) }
            }
        }
    }

    private fun completeImport(result: MethodChannel.Result, failure: String?) {
        activity.runOnUiThread {
            if (pending !== result) return@runOnUiThread
            pending = null
            if (failure == null) result.success(null) else result.error(failure, null, null)
        }
    }

    private class UnsupportedFlash : IOException()

    private companion object {
        const val REQUEST_FILE = 30573
        const val REQUEST_FOLDER = 30574
        const val INSPECT = 0
        const val LIST = 1
        const val SEARCH = 2
        val IDENTITY = Regex("[0-9a-f]{64}")
    }
}
