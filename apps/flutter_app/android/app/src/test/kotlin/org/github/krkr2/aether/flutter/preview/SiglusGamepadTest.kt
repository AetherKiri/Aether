package org.github.krkr2.aether.flutter.preview

import org.junit.Assert.assertEquals
import org.junit.Test

class SiglusGamepadTest {
    @Test
    fun rawButtonsFollowKeyboardBindingsAndRetainTheirOriginalRelease() {
        val events = mutableListOf<Pair<Int, Boolean>>()
        val pad = SiglusGamepad { key, down -> events.add(key to down) }
        pad.button(SiglusGamepad.VIRTUAL_DEVICE, 0, 0, true)
        pad.bindings = pad.bindings.toMutableList().apply { this[0] = 0 }
        pad.releaseDevice(SiglusGamepad.VIRTUAL_DEVICE)
        pad.button(10, 31, 31, true)
        pad.releaseDevice(10)
        assertEquals(
            listOf(13 to true, 0x200 to true, 13 to false, 0x200 to false, 0x21f to true, 0x21f to false),
            events,
        )
    }

    @Test
    fun keyboardButtonsAndAxesKeepSharedKeysHeldUntilTheirLastRelease() {
        val events = mutableListOf<Pair<Int, Boolean>>()
        val pad = SiglusGamepad { key, down -> events.add(key to down) }
        pad.keyboard(37, true)
        pad.axis(5, 0, -0.6f, 13, 14)
        pad.button(5, 21, 13, true)
        pad.axis(5, 0, -0.4f, 13, 14)
        pad.button(5, 21, 13, false)
        assertEquals(listOf(37 to true, 0x20d to true), events)
        pad.axis(5, 0, -0.3f, 13, 14)
        pad.releaseAll()
        assertEquals(listOf(37 to true, 0x20d to true, 0x20d to false, 37 to false), events)
    }
}
