package org.github.krkr2.aether.flutter.preview

import android.view.InputDevice
import android.view.KeyEvent

internal fun siglusGamepadButton(event: KeyEvent): Int? {
    if (!event.isFromSource(InputDevice.SOURCE_GAMEPAD) &&
        !event.isFromSource(InputDevice.SOURCE_JOYSTICK) &&
        !event.isFromSource(InputDevice.SOURCE_DPAD)
    ) return null
    return when (event.keyCode) {
        KeyEvent.KEYCODE_BUTTON_A, KeyEvent.KEYCODE_DPAD_CENTER -> 0
        KeyEvent.KEYCODE_BUTTON_B -> 1
        KeyEvent.KEYCODE_BUTTON_X -> 2
        KeyEvent.KEYCODE_BUTTON_Y -> 3
        KeyEvent.KEYCODE_BUTTON_SELECT, KeyEvent.KEYCODE_BACK -> 4
        KeyEvent.KEYCODE_BUTTON_MODE -> 5
        KeyEvent.KEYCODE_BUTTON_START -> 6
        KeyEvent.KEYCODE_BUTTON_THUMBL -> 7
        KeyEvent.KEYCODE_BUTTON_THUMBR -> 8
        KeyEvent.KEYCODE_BUTTON_L1 -> 9
        KeyEvent.KEYCODE_BUTTON_R1 -> 10
        KeyEvent.KEYCODE_DPAD_UP -> 11
        KeyEvent.KEYCODE_DPAD_DOWN -> 12
        KeyEvent.KEYCODE_DPAD_LEFT -> 13
        KeyEvent.KEYCODE_DPAD_RIGHT -> 14
        KeyEvent.KEYCODE_BUTTON_C -> 15
        KeyEvent.KEYCODE_BUTTON_Z -> 16
        KeyEvent.KEYCODE_BUTTON_L2 -> 21
        KeyEvent.KEYCODE_BUTTON_R2 -> 22
        in KeyEvent.KEYCODE_BUTTON_1..KeyEvent.KEYCODE_BUTTON_16 ->
            event.keyCode - KeyEvent.KEYCODE_BUTTON_1
        else -> null
    }
}
