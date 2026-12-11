package org.github.krkr2.aether.flutter.preview

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class SiglusWebTargetTest {
    @Test fun acceptsWebTargetsAndPreservesEncodedComponents() {
        val tail = "://example.invalid:8080/a%20b?q=x%26y#Part"
        assertEquals("https$tail", siglusWebTarget("HTTPS$tail"))
        assertEquals("http$tail", siglusWebTarget("http$tail"))
    }

    @Test fun consumesFileRequestsAndMalformedTargetsWithoutOpeningThem() {
        for (value in listOf(null, "", "/data/game/manual.html", "manual.html", "//example.invalid",
            "file:///tmp/test", "content://provider/test", "intent://scan", "javascript:alert(1)",
            "https:", "https:///empty", "https://bad host", "http://host/%zz")) {
            assertNull(value, siglusWebTarget(value))
        }
    }
}
