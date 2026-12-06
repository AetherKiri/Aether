package org.github.krkr2.aether.flutter.preview

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        val preferences = getSharedPreferences("aether_flutter_preview", Context.MODE_PRIVATE)
        val shellKey = "shell"
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "aether/runtime_player")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "loadShell" -> result.success(preferences.getString(shellKey, null))
                    "saveShell" -> {
                        val value = call.arguments as? String
                        if (value == null) {
                            result.error("invalid_settings", null, null)
                        } else {
                            preferences.edit().putString(shellKey, value).apply()
                            result.success(null)
                        }
                    }
                    "openExternalUrl" -> result.success(openExternalUrl(call.arguments as? String))
                    "chooseFolder" -> result.error(
                        "interface_preview",
                        getString(R.string.import_unavailable),
                        null,
                    )
                    else -> result.notImplemented()
                }
            }
    }

    private fun openExternalUrl(value: String?): Boolean {
        val url = value?.let(Uri::parse) ?: return false
        if (url.scheme != "https" || url.host.isNullOrEmpty()) return false

        return try {
            startActivity(Intent(Intent.ACTION_VIEW, url))
            true
        } catch (_: ActivityNotFoundException) {
            false
        }
    }
}
