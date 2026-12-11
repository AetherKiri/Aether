package org.github.krkr2.aether.flutter.preview

import java.net.URI
import java.net.URISyntaxException

// Siglus uses the same request for a website and a local game file.
internal fun siglusWebTarget(target: String?): String? {
    if (target.isNullOrEmpty()) return null
    val uri = try { URI(target) } catch (_: URISyntaxException) { return null }
    val scheme = uri.scheme?.lowercase()
    if ((scheme != "http" && scheme != "https") || uri.host.isNullOrEmpty()) return null
    return scheme + target.substring(uri.scheme.length)
}
