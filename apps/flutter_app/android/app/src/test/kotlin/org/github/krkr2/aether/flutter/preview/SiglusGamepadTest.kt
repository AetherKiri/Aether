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

    @Test
    fun modalControllerHandoffReleasesPhysicalKeysWithoutReleasingOtherHolders() {
        val events = mutableListOf<Pair<Int, Boolean>>()
        val pad = SiglusGamepad { key, down -> events.add(key to down) }
        pad.keyboard(13, true)
        pad.button(SiglusGamepad.VIRTUAL_DEVICE, 0, 0, true)
        pad.button(5, 96, 0, true)
        pad.button(5, 97, 1, true)

        pad.releasePhysical()
        pad.button(5, 96, 0, false)
        pad.button(5, 97, 1, false)
        assertEquals(
            listOf(13 to true, 0x200 to true, 27 to true, 0x201 to true, 27 to false, 0x201 to false),
            events,
        )

        pad.keyboard(13, false)
        pad.releaseDevice(SiglusGamepad.VIRTUAL_DEVICE)
        assertEquals(listOf(13 to false, 0x200 to false), events.takeLast(2))
    }

    @Test
    fun heldAxisDirectionsWaitForNeutralAfterFlutterClosesItsModal() {
        val events = mutableListOf<Pair<Int, Boolean>>()
        val pad = SiglusGamepad { key, down -> events.add(key to down) }
        pad.axis(5, 0, -0.8f, 13, 14)
        pad.releasePhysical()
        pad.axis(5, 0, -0.7f, 13, 14)
        pad.axis(6, 1, 0.8f, 11, 12, blocked = true)
        pad.axis(6, 1, 0.8f, 11, 12)
        assertEquals(listOf(37 to true, 0x20d to true, 37 to false, 0x20d to false), events)

        pad.axis(5, 0, 0.0f, 13, 14, blocked = true)
        pad.axis(5, 0, -0.8f, 13, 14)
        pad.releaseDevice(6)
        pad.axis(6, 1, 0.8f, 11, 12)
        assertEquals(listOf(37 to true, 0x20d to true, 40 to true, 0x20c to true), events.takeLast(4))

        pad.releaseAll()
        pad.axis(5, 0, -0.8f, 13, 14)
        pad.axis(6, 1, 0.8f, 11, 12)
        assertEquals(listOf(37 to false, 0x20d to false, 40 to false, 0x20c to false), events.takeLast(4))
        pad.axis(5, 0, 0.0f, 13, 14)
        pad.axis(5, 0, -0.8f, 13, 14)
        assertEquals(listOf(37 to true, 0x20d to true), events.takeLast(2))
    }
}
