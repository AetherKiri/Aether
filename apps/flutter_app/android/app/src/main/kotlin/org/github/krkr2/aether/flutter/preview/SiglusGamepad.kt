package org.github.krkr2.aether.flutter.preview

internal class SiglusGamepad(private val send: (key: Int, down: Boolean) -> Unit) {
    companion object {
        const val BUTTON_COUNT = 32
        const val VIRTUAL_DEVICE = -2
        private const val KEYBOARD_DEVICE = -3
        private const val RAW_FIRST = 0x200
        private const val AXIS_FIRST = 512
        private const val AXIS_PRESS = 0.55f
        private const val AXIS_RELEASE = 0.35f

        val defaults = List(BUTTON_COUNT) { button ->
            when (button) {
                0 -> 13
                1, 6 -> 27
                2 -> 32
                3 -> 17
                4 -> 9
                9 -> 33
                10 -> 34
                11 -> 38
                12 -> 40
                13 -> 37
                14 -> 39
                else -> 0
            }
        }
    }

    private data class Source(val device: Int, val control: Int)
    private val held = mutableMapOf<Source, List<Int>>()
    private val counts = mutableMapOf<Int, Int>()
    private val axesWaitingForNeutral = mutableSetOf<Source>()
    var bindings = defaults

    fun keyboard(code: Int, down: Boolean) {
        change(Source(KEYBOARD_DEVICE, code), listOf(code), down)
    }

    fun button(device: Int, control: Int, button: Int, down: Boolean) {
        if (button !in 0 until BUTTON_COUNT) return
        val vk = bindings[button]
        // The raw button goes last so Siglus records the active input family.
        val raw = RAW_FIRST + button
        change(Source(device, control), if (vk == 0) listOf(raw) else listOf(vk, raw), down)
    }

    fun axis(device: Int, axis: Int, value: Float, negative: Int, positive: Int, blocked: Boolean = false) {
        for ((index, target) in listOf(negative, positive).withIndex()) {
            val control = AXIS_FIRST + axis * 2 + index
            val source = Source(device, control)
            val magnitude = if (index == 0) -value else value
            if (magnitude < AXIS_RELEASE) axesWaitingForNeutral.remove(source)
            if (blocked) {
                if (magnitude >= AXIS_PRESS) axesWaitingForNeutral.add(source)
            } else if (source !in axesWaitingForNeutral) {
                val threshold = if (source in held) AXIS_RELEASE else AXIS_PRESS
                button(device, control, target, magnitude >= threshold)
            }
        }
    }

    fun releaseDevice(device: Int) {
        axesWaitingForNeutral.removeAll { it.device == device }
        for (source in held.keys.filter { it.device == device }) change(source, emptyList(), false)
    }

    fun releasePhysical() {
        for (source in held.keys.filter { it.device != KEYBOARD_DEVICE && it.device != VIRTUAL_DEVICE }) {
            if (source.control >= AXIS_FIRST) axesWaitingForNeutral.add(source)
            change(source, emptyList(), false)
        }
    }

    fun releaseAll() {
        // A pause or native modal can release keys without the controller returning to neutral.
        axesWaitingForNeutral.addAll(held.keys.filter { it.control >= AXIS_FIRST })
        for (key in counts.keys) send(key, false)
        held.clear()
        counts.clear()
    }

    private fun change(source: Source, keys: List<Int>, down: Boolean) {
        val active = if (down) {
            if (held.putIfAbsent(source, keys) != null) return
            keys
        } else {
            held.remove(source) ?: return
        }
        for (key in active) {
            val count = counts.getOrDefault(key, 0)
            val next = count + if (down) 1 else -1
            if (next == 0) counts.remove(key) else counts[key] = next
            if (count == 0 || next == 0) send(key, down)
        }
    }
}
