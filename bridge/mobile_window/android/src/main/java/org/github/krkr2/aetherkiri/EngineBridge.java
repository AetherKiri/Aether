package org.github.krkr2.aetherkiri;

import android.app.Activity;
import android.app.AlertDialog;
import android.app.Application;
import android.os.Looper;
import android.widget.EditText;
import android.content.Context;
import android.system.ErrnoException;
import android.system.Os;
import android.util.Log;

import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;

/** Supplies the engine's JNI bridge before Godot starts any runtime threads. */
public final class EngineBridge extends Application {
    @Override
    protected void attachBaseContext(Context base) {
        super.attachBaseContext(base);
        // OpenCV queries OpenMP in a native initializer. Some Android kernels
        // reject its CPU affinity probe, so leave thread placement to Android.
        try {
            Os.setenv("KMP_AFFINITY", "disabled", true);
        } catch (ErrnoException error) {
            Log.e("Aether", "Could not disable OpenMP CPU affinity", error);
        }
    }

    @Override
    public void onCreate() {
        super.onCreate();
        try {
            // Loading engine_api as a dependency of a GDExtension skips JNI_OnLoad.
            System.loadLibrary("engine_api");
            nativeSetApplicationContext(this);
        } catch (UnsatisfiedLinkError error) {
            Log.e("Aether", "Could not initialize the native engine bridge", error);
        }
    }

    // Called by the synchronous script API on the engine thread. Back, cancel
    // and host teardown all return null, distinct from an accepted empty name.
    public static String showInputBox(Activity activity, String title, String prompt,
                                      String initial, String ok, String cancel) {
        if (Looper.myLooper() == Looper.getMainLooper() || activity == null) return null;
        CountDownLatch done = new CountDownLatch(1);
        AtomicReference<String> result = new AtomicReference<>();
        AtomicReference<AlertDialog> current = new AtomicReference<>();
        activity.runOnUiThread(() -> {
            if (activity.isFinishing() || activity.isDestroyed() || done.getCount() == 0) {
                done.countDown();
                return;
            }
            try {
                EditText input = new EditText(activity);
                input.setSingleLine(true);
                input.setText(initial);
                input.selectAll();
                AlertDialog dialog = new AlertDialog.Builder(activity)
                        .setTitle(title).setMessage(prompt).setView(input)
                        .setPositiveButton(ok.isEmpty() ? activity.getString(android.R.string.ok) : ok,
                                (d, which) -> result.set(input.getText().toString()))
                        .setNegativeButton(cancel.isEmpty()
                                ? activity.getString(android.R.string.cancel) : cancel, null)
                        .setOnDismissListener(d -> done.countDown())
                        .create();
                current.set(dialog);
                dialog.show();
                input.requestFocus();
            } catch (RuntimeException e) {
                Log.w("Aether", "Could not present text input", e);
                done.countDown();
            }
        });
        try {
            while (!done.await(250, TimeUnit.MILLISECONDS)) {
                if (activity.isFinishing() || activity.isDestroyed()) break;
            }
            return result.get();
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            return null;
        } finally {
            if (done.getCount() != 0) {
                done.countDown();
                activity.runOnUiThread(() -> {
                    AlertDialog dialog = current.get();
                    if (dialog != null && dialog.isShowing()) dialog.dismiss();
                });
            }
        }
    }

    private static native void nativeSetApplicationContext(Context context);
}
