package org.github.krkr2.aetherkiri;

import android.app.Application;
import android.content.Context;
import android.system.ErrnoException;
import android.system.Os;
import android.util.Log;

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

    private static native void nativeSetApplicationContext(Context context);
}
