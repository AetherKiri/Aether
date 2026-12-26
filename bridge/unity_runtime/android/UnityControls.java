package org.aether.unity;

import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.PorterDuff;
import android.os.*;
import android.view.Surface;
import java.nio.ByteBuffer;
import java.util.Arrays;

/** One session's Godot-side endpoint. Unity shares just the overlay surface.
 * The full-size RGBA buffer stays in this process, outside Binder messages. */
public final class UnityControls {
    static final int SURFACE = 1, TOUCH = 2, REGIONS = 3, KEY = 4, POINTER = 5, KEYBOARD = 6, RESET = 7;
    private final String state;
    final Messenger receiver = new Messenger(new Handler(Looper.getMainLooper(), this::receive));
    private Messenger player;
    private Surface surface;
    private Bitmap bitmap;
    private final Paint paint = new Paint(Paint.FILTER_BITMAP_FLAG);
    private float[] regions, metrics;
    private float[] touches = new float[64];
    private int count;
    private boolean closed;

    UnityControls(String state) { this.state = state; }
    public String statePath() { return state; }

    static void send(Messenger target, Message message) {
        if (target == null) return;
        try {
            target.send(message);
        } catch (RemoteException ignored) {
            // Unity can exit between the activity result and the next Godot tick.
        }
    }

    private synchronized boolean receive(Message message) {
        if (message.what == SURFACE) {
            Surface incoming = (Surface)message.obj;
            if (closed) {
                if (incoming != null) incoming.release();
                return true;
            }
            if (surface != null) surface.release();
            surface = incoming;
            player = message.replyTo;
            if (surface != null) {
                metrics = message.getData().getFloatArray("metrics");
                if (bitmap != null) draw();
            }
        } else if (!closed && message.what == TOUCH) {
            float[] points = message.getData().getFloatArray("points");
            if (count + points.length > touches.length)
                touches = Arrays.copyOf(touches, Math.max(touches.length * 2, count + points.length));
            System.arraycopy(points, 0, touches, count, points.length);
            count += points.length;
        } else if (!closed && message.what == RESET) {
            count = 4;
            touches[0] = -1;
        }
        return true;
    }

    public synchronized float[] takeMetrics() {
        float[] result = metrics;
        metrics = null;
        return result;
    }

    public synchronized float[] pollTouches() {
        if (count == 0) return null;
        float[] result = Arrays.copyOf(touches, count);
        count = 0;
        return result;
    }

    public synchronized void present(byte[] pixels, int width, int height, float[] hitRegions) {
        if (closed || pixels.length != width * height * 4) return;
        if (bitmap == null || bitmap.getWidth() != width || bitmap.getHeight() != height)
            bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888);
        bitmap.copyPixelsFromBuffer(ByteBuffer.wrap(pixels));
        regions = hitRegions;
        draw();
    }

    private void draw() {
        if (surface == null || !surface.isValid()) return;
        try {
            Canvas canvas = surface.lockCanvas(null);
            try {
                canvas.drawColor(0, PorterDuff.Mode.CLEAR);
                canvas.drawBitmap(bitmap, null, canvas.getClipBounds(), paint);
            } finally {
                surface.unlockCanvasAndPost(canvas);
            }
            Message message = Message.obtain(null, REGIONS);
            message.getData().putFloatArray("rects", regions);
            send(player, message);
        } catch (Surface.OutOfResourcesException | IllegalArgumentException | IllegalStateException error) {
            android.util.Log.w("AetherUnity", "Controls surface unavailable", error);
        }
    }

    public synchronized void key(int code, boolean pressed) {
        send(player, Message.obtain(null, KEY, code, pressed ? 1 : 0));
    }

    public synchronized void pointer(int kind, float x, float y, float scroll, int button, boolean pressed) {
        Message message = Message.obtain(null, POINTER, kind, button);
        Bundle data = message.getData();
        data.putFloat("x", x);
        data.putFloat("y", y);
        data.putFloat("scroll", scroll);
        data.putBoolean("pressed", pressed);
        send(player, message);
    }

    public synchronized void showKeyboard() {
        send(player, Message.obtain(null, KEYBOARD));
    }

    public synchronized void close() {
        closed = true;
        if (surface != null) surface.release();
        surface = null;
        player = null;
        bitmap = null;
    }
}
