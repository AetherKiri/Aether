package org.aether.unity;

import android.graphics.PixelFormat;
import android.os.*;
import android.view.*;
import android.view.inputmethod.*;
import java.lang.reflect.Method;
import static org.aether.unity.UnityControls.*;

/** Full-window controls, independent of the game's fitted viewport. */
final class UnityControlsView extends SurfaceView implements SurfaceHolder.Callback {
    private final Messenger host;
    private final Messenger receiver = new Messenger(new Handler(Looper.getMainLooper(), this::receive));
    private final View player;
    private final Method key, position, button, scroll, clear, updatePointer;
    private float[] regions = new float[0];

    UnityControlsView(UnityGameActivity activity, View player, Class<?> bridge, Messenger host, Method updatePointer)
            throws ReflectiveOperationException {
        super(activity);
        this.host = host;
        this.player = player;
        key = bridge.getMethod("injectKey", int.class, boolean.class);
        position = bridge.getMethod("injectMousePosition", float.class, float.class, boolean.class);
        button = bridge.getMethod("injectMouseButton", int.class, boolean.class);
        scroll = bridge.getMethod("injectScroll", float.class);
        clear = bridge.getMethod("clearInjectedInput");
        this.updatePointer = updatePointer; // Only Mono has a second, Win32 cursor API.
        setZOrderOnTop(true);
        getHolder().setFormat(PixelFormat.TRANSLUCENT);
        getHolder().addCallback(this);
    }

    @Override public void surfaceCreated(SurfaceHolder holder) {}
    @Override public void surfaceChanged(SurfaceHolder holder, int format, int width, int height) {
        publishSurface();
    }
    @Override public WindowInsets onApplyWindowInsets(WindowInsets insets) {
        post(this::publishSurface);
        return super.onApplyWindowInsets(insets);
    }
    private void publishSurface() {
        Surface surface = getHolder().getSurface();
        if (!isAttachedToWindow() || !surface.isValid() || getWidth() <= 0 || getHeight() <= 0) return;
        WindowInsets insets = getRootWindowInsets();
        int left = 0, top = 0, right = 0, bottom = 0;
        if (insets != null) {
            if (Build.VERSION.SDK_INT >= 30) {
                android.graphics.Insets safe = insets.getInsets(WindowInsets.Type.systemBars() | WindowInsets.Type.displayCutout());
                left = safe.left; top = safe.top; right = safe.right; bottom = safe.bottom;
            } else {
                left = insets.getSystemWindowInsetLeft(); top = insets.getSystemWindowInsetTop();
                right = insets.getSystemWindowInsetRight(); bottom = insets.getSystemWindowInsetBottom();
            }
        }
        float d = getResources().getDisplayMetrics().density;
        Message message = Message.obtain(null, SURFACE, surface);
        message.replyTo = receiver;
        message.getData().putFloatArray("metrics", new float[] {
            getWidth()/d, getHeight()/d, left/d, top/d, (getWidth()-left-right)/d, (getHeight()-top-bottom)/d, d
        });
        send(host, message);
    }
    @Override public void surfaceDestroyed(SurfaceHolder holder) {
        send(host, Message.obtain(null, SURFACE));
    }

    private boolean receive(Message message) {
        if (!isAttachedToWindow()) return true;
        try {
            if (message.what == REGIONS) {
                regions = message.getData().getFloatArray("rects");
            } else if (hasWindowFocus()) {
                if (message.what == KEY) key.invoke(null, message.arg1, message.arg2 != 0);
                if (message.what == POINTER) pointer(message.arg1, message.arg2, message.getData());
                if (message.what == KEYBOARD) {
                    setFocusableInTouchMode(true);
                    requestFocus();
                    getContext().getSystemService(InputMethodManager.class).showSoftInput(this, 0);
                }
            }
        } catch (ReflectiveOperationException error) {
            android.util.Log.e("AetherUnity", "Controls input failed", error);
        }
        return true;
    }

    @Override public InputConnection onCreateInputConnection(EditorInfo info) {
        info.inputType = android.text.InputType.TYPE_NULL;
        info.imeOptions = EditorInfo.IME_FLAG_NO_EXTRACT_UI;
        return new BaseInputConnection(player, false);
    }

    void reset() {
        send(host, Message.obtain(null, RESET));
        try { clear.invoke(null); }
        catch (ReflectiveOperationException error) { android.util.Log.e("AetherUnity", "Input reset failed", error); }
    }

    private void pointer(int kind, int code, Bundle data) throws ReflectiveOperationException {
        float x = data.getFloat("x"), y = data.getFloat("y");
        boolean pressed = data.getBoolean("pressed");
        if (kind == 0 || (kind == 1 && x >= 0 && y >= 0)) {
            float px = (x * getWidth() - player.getX() - player.getPivotX()) / player.getScaleX() + player.getPivotX();
            float py = (y * getHeight() - player.getY() - player.getPivotY()) / player.getScaleY() + player.getPivotY();
            boolean inside = px >= 0 && px < player.getWidth() && py >= 0 && py < player.getHeight();
            // Suppress presses in the letterbox, but never lose a drag release.
            if (inside || kind == 0) {
                position.invoke(null, px / player.getWidth(), py / player.getHeight(), true);
                if (updatePointer != null) updatePointer.invoke(null, (int)px, (int)py);
            } else if (pressed) return;
        }
        if (kind == 1) button.invoke(null, code, pressed);
        if (kind == 2) scroll.invoke(null, data.getFloat("scroll"));
        if (kind == 3) position.invoke(null, 0f, 0f, false);
    }

    private boolean hit(float x, float y) {
        for (int i = 0; i + 3 < regions.length; i += 4)
            if (x >= regions[i] && y >= regions[i+1] && x < regions[i]+regions[i+2] && y < regions[i+1]+regions[i+3]) return true;
        return false;
    }

    @Override public boolean onTouchEvent(MotionEvent event) {
        int action = event.getActionMasked();
        if (action == MotionEvent.ACTION_DOWN && !hit(event.getX()/getWidth(), event.getY()/getHeight())) return false;
        int phase;
        switch (action) {
            case MotionEvent.ACTION_DOWN: case MotionEvent.ACTION_POINTER_DOWN: phase = 0; break;
            case MotionEvent.ACTION_MOVE: phase = 1; break;
            case MotionEvent.ACTION_UP: case MotionEvent.ACTION_POINTER_UP: phase = 2; break;
            case MotionEvent.ACTION_CANCEL: phase = 3; break;
            default: return true;
        }
        boolean all = phase == 1 || phase == 3;
        float[] points = new float[4 * (all ? event.getPointerCount() : 1)];
        for (int i = 0; i < points.length / 4; ++i) {
            int index = all ? i : event.getActionIndex();
            points[4*i] = event.getPointerId(index);
            points[4*i+1] = phase;
            points[4*i+2] = event.getX(index)/getWidth();
            points[4*i+3] = event.getY(index)/getHeight();
        }
        Message message = Message.obtain(null, TOUCH);
        message.getData().putFloatArray("points", points);
        send(host, message);
        return true;
    }
}
