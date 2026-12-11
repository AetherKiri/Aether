package org.github.krkr2.aether.flutter.preview

import android.net.Uri
import android.os.SystemClock
import android.util.Base64
import java.net.HttpURLConnection
import java.net.URL

private const val MAX_RESPONSE = 2046
private const val MAX_REDIRECTS = 5
private const val NETWORK_TIMEOUT_MS = 15_000

internal fun fetchSoftPalResponse(address: String?): String = runCatching {
    var url = address?.let(::URL) ?: return "ok=0"
    val deadline = SystemClock.elapsedRealtime() + NETWORK_TIMEOUT_MS
    for (attempt in 0..MAX_REDIRECTS) {
        val timeRemaining = (deadline - SystemClock.elapsedRealtime()).toInt()
        if (timeRemaining <= 0 || url.protocol !in setOf("http", "https") ||
            url.host.isEmpty() || url.userInfo != null || Thread.currentThread().isInterrupted
        ) return "ok=0"
        val connection = url.openConnection() as HttpURLConnection
        try {
            connection.instanceFollowRedirects = false
            connection.connectTimeout = timeRemaining
            connection.readTimeout = timeRemaining
            connection.useCaches = false
            connection.setRequestProperty("Accept-Encoding", "identity")
            val code = connection.responseCode
            if (code in setOf(301, 302, 303, 307, 308)) {
                url = URL(url, connection.getHeaderField("Location") ?: return "ok=0")
                continue
            }
            if (code !in 200..399 || connection.contentLength > MAX_RESPONSE) return "ok=0"
            val buffer = ByteArray(MAX_RESPONSE + 1)
            var length = 0
            connection.inputStream.use { stream ->
                while (length < buffer.size) {
                    if (SystemClock.elapsedRealtime() >= deadline || Thread.currentThread().isInterrupted) return "ok=0"
                    val count = stream.read(buffer, length, buffer.size - length)
                    if (count < 0) break
                    length += count
                }
            }
            if (length > MAX_RESPONSE) return "ok=0"
            val body = Base64.encodeToString(buffer, 0, length, Base64.NO_WRAP)
            return "ok=1&body=" + Uri.encode(body)
        } finally {
            connection.disconnect()
        }
    }
    "ok=0"
}.getOrDefault("ok=0")
