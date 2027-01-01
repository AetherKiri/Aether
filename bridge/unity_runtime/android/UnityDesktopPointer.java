package org.aether.unity;

import android.view.MotionEvent;
import android.view.View;
import java.lang.reflect.Method;

/** Desktop menus that poll the selection on mouse-up must keep hover after release. */
final class UnityDesktopPointer {
    private final Method position, button, clear;
    private int held = -1;

    UnityDesktopPointer(Class<?> bridge) throws ReflectiveOperationException {
        position = bridge.getMethod("injectMousePosition", float.class, float.class, boolean.class);
        button = bridge.getMethod("injectMouseButton", int.class, boolean.class);
        clear = bridge.getMethod("clearInjectedInput");
    }

    boolean dispatch(MotionEvent event, float x, float y, View view) throws ReflectiveOperationException {
        if (!event.isFromSource(android.view.InputDevice.SOURCE_TOUCHSCREEN)) return false;
        int action = event.getActionMasked();
        if (action == MotionEvent.ACTION_CANCEL) {
            reset();
            return true;
        }
        int width = view.getWidth(), height = view.getHeight();
        if (width <= 0 || height <= 0) return true;
        if (held < 0 && (action != MotionEvent.ACTION_DOWN || x < 0 || x >= width || y < 0 || y >= height))
            return true;
        if (action == MotionEvent.ACTION_POINTER_DOWN && held == 0) {
            clear.invoke(null);
            held = -1;
        }
        position.invoke(null, x / width, y / height, true);
        if (held < 0) {
            held = action == MotionEvent.ACTION_POINTER_DOWN ? 1 : 0;
            button.invoke(null, held, true);
        } else if (action == MotionEvent.ACTION_UP || action == MotionEvent.ACTION_POINTER_UP) {
            button.invoke(null, held, false);
            held = -1;
        }
        return true;
    }

    void reset() {
        held = -1;
        try { clear.invoke(null); }
        catch (ReflectiveOperationException e) { android.util.Log.w("AetherUnity", "Pointer reset failed", e); }
    }
}
