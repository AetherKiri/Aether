package org.github.krkr2.aether.flutter.preview

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class RuntimeTextInputTest {
    @Test fun enablesGameTextInputForRuntimesWithAnEditableTextState() {
        for (runtime in listOf("kirikiri", "avg32", "reallive", "nexas")) {
            assertTrue(runtime, usesGameTextInput(runtime))
        }
        for (runtime in listOf("uk2", "siglus", "majiro", "systemc", "", null)) {
            assertFalse(runtime, usesGameTextInput(runtime))
        }
    }
}
