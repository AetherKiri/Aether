package org.aether.mobile;

import android.app.Activity;
import android.content.pm.PackageManager;
import android.os.Build;
import android.util.Log;
import android.view.Display;
import android.view.Window;
import android.view.WindowManager;
import androidx.core.view.WindowCompat;
import androidx.core.view.WindowInsetsCompat;
import org.godotengine.godot.Godot;
import org.godotengine.godot.GodotActivity;

/** Godot owns PiP entry and lifecycle; Aether gates it on an open game. */
public final class MobileWindow {
    private MobileWindow() {}

    public static boolean isSupported(Activity activity) {
        return activity instanceof GodotActivity && Build.VERSION.SDK_INT >= 26
            && activity.getPackageManager().hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE);
    }

    public static boolean isInPictureInPicture(Activity activity) {
        return Build.VERSION.SDK_INT >= 26 && activity != null && activity.isInPictureInPictureMode();
    }

    // The active mode can be 60 Hz even when the panel supports 120 Hz.
    // Only consider modes that keep the current resolution.
    public static float supportedRefreshRate(Activity activity, int fps) {
        if (Build.VERSION.SDK_INT < 23 || activity == null) return 0;
        Display display = activity.getWindowManager().getDefaultDisplay();
        Display.Mode current = display.getMode();
        float highest = current.getRefreshRate();
        float preferred = Float.POSITIVE_INFINITY;
        for (Display.Mode mode : display.getSupportedModes()) {
            if (mode.getPhysicalWidth() == current.getPhysicalWidth()
                    && mode.getPhysicalHeight() == current.getPhysicalHeight()) {
                float rate = mode.getRefreshRate();
                highest = Math.max(highest, rate);
                if (Math.round(rate) >= fps) preferred = Math.min(preferred, rate);
            }
        }
        return fps > 0 ? Math.min(preferred, highest) : highest;
    }

    public static void requestFrameRate(Activity activity, int fps) {
        if (Build.VERSION.SDK_INT < 23 || activity == null) return;
        activity.runOnUiThread(() -> {
            if (activity.isFinishing() || activity.isDestroyed()) return;
            Window window = activity.getWindow();
            WindowManager.LayoutParams params = window.getAttributes();
            // Only hint for an explicit high rate. Release the hint in the
            // library or on automatic mode so Android can manage idle power.
            float preferred = fps > 60 ? supportedRefreshRate(activity, fps) : 0;
            if (params.preferredRefreshRate != preferred) {
                params.preferredRefreshRate = preferred;
                window.setAttributes(params);
            }
        });
    }

    public static void configure(Activity activity, boolean gameActive, boolean enabled, String background) {
        if (!(activity instanceof GodotActivity)) return;
        activity.runOnUiThread(() -> {
            if (activity.isFinishing() || activity.isDestroyed()) return;
            Godot godot = ((GodotActivity) activity).getGodot();
            if (godot != null) {
                // Update Godot's own state so its onResume does not re-enter
                // immersive mode while the library or settings are visible.
                godot.enableImmersiveMode(gameActive);
                godot.setWindowColor(background);
                if (!gameActive) {
                    // SDL/fullscreen activity themes can retain this legacy
                    // flag, even after Godot stops requesting immersive mode.
                    Window window = activity.getWindow();
                    window.clearFlags(WindowManager.LayoutParams.FLAG_FULLSCREEN);
                    WindowCompat.getInsetsController(window, window.getDecorView())
                        .show(WindowInsetsCompat.Type.statusBars());
                }
            }
            // System bars must work even on devices without PiP support.
            if (!isSupported(activity)) return;
            try {
                // Godot 4.7 also sends any explicit ratio as the expanded PiP
                // ratio. Android rejects a normal ratio for expanded PiP on
                // devices that support it, preventing automatic entry. Let the
                // system choose its default ratio; Godot still supplies the
                // source bounds and handles Home on older Android versions.
                ((GodotActivity) activity).updatePiPParams(gameActive && enabled, null);
            } catch (IllegalArgumentException | IllegalStateException error) {
                Log.w("AetherPiP", "Picture in Picture is unavailable", error);
            }
        });
    }
}
