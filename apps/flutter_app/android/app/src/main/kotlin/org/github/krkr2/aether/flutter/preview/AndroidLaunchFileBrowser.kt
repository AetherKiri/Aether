package org.github.krkr2.aether.flutter.preview

import android.app.Activity
import android.app.AlertDialog
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.File

internal class AndroidLaunchFileBrowser(private val activity: Activity) {
    class Directory(json: JSONObject) {
        val path = json.getString("directory")
        val parent = if (json.isNull("parent")) null else json.getString("parent")
        val entries = json.getJSONArray("entries").let { array ->
            List(array.length()) { index ->
                val row = array.getJSONObject(index)
                Entry(row.getString("name"), row.getString("path"), row.getBoolean("directory"))
            }.sortedWith(compareBy({ !it.folder }, { it.name.lowercase() }, { it.name }))
        }
    }

    data class Entry(val name: String, val path: String, val folder: Boolean)

    private var pending: MethodChannel.Result? = null
    private var dialog: AlertDialog? = null

    fun choose(
        path: String,
        listFiles: (String, String?, (Directory?) -> Unit) -> Unit,
        result: MethodChannel.Result,
    ) {
        if (pending != null || activity.isFinishing) {
            result.success(null)
            return
        }
        pending = result

        fun show(directory: String?) {
            listFiles(path, directory) { listing ->
                if (pending !== result) return@listFiles
                if (activity.isFinishing) {
                    cancel()
                    return@listFiles
                }
                if (listing == null) {
                    pending = null
                    dialog = null
                    result.error("entry_missing", activity.getString(R.string.launch_file_picker_unavailable), null)
                    return@listFiles
                }
                val parent = listing.parent
                val entries = listing.entries
                val labels = buildList {
                    if (parent != null) add(activity.getString(R.string.launch_file_picker_parent))
                    entries.forEach { add(if (it.folder) "${it.name}/" else it.name) }
                }.toTypedArray()
                val builder = AlertDialog.Builder(activity)
                    .setTitle(parent?.let { File(listing.path).name }
                        ?: activity.getString(R.string.launch_file_picker_title))
                    .setNegativeButton(android.R.string.cancel) { _, _ -> cancel() }
                    .setOnCancelListener { cancel() }
                if (labels.isEmpty()) {
                    builder.setMessage(R.string.launch_file_picker_empty)
                } else {
                    builder.setItems(labels) { _, index ->
                        dialog = null
                        if (parent != null && index == 0) {
                            show(parent)
                        } else {
                            val entry = entries[index - if (parent == null) 0 else 1]
                            if (entry.folder) show(entry.path) else finish(entry.path)
                        }
                    }
                }
                dialog = builder.show()
            }
        }

        show(null)
    }

    fun cancel() = finish(null)

    private fun finish(selected: String?) {
        val result = pending
        pending = null
        dialog?.dismiss()
        dialog = null
        result?.success(selected)
    }
}
