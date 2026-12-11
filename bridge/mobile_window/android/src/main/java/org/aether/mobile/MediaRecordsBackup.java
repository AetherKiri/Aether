package org.aether.mobile;

import android.app.Activity;
import android.content.ContentResolver;
import android.net.Uri;
import androidx.activity.ComponentActivity;
import androidx.activity.result.ActivityResultLauncher;
import androidx.activity.result.contract.ActivityResultContracts.CreateDocument;
import androidx.lifecycle.Lifecycle;
import androidx.lifecycle.LifecycleEventObserver;
import androidx.lifecycle.LifecycleOwner;
import java.io.IOException;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.util.UUID;

/** Writes legacy media records into the JSON document selected in the system Save dialog. */
public final class MediaRecordsBackup {
    private static boolean busy;
    private static String result = "";

    private MediaRecordsBackup() {}

    public static synchronized boolean save(Activity activity, String payload, String filename) {
        if (busy || !(activity instanceof ComponentActivity) || activity.isFinishing()
                || activity.isDestroyed() || payload == null || payload.isEmpty()
                || filename == null || filename.isEmpty()) {
            return false;
        }
        Request request = new Request((ComponentActivity) activity, payload, filename);
        busy = true;
        result = "";
        try {
            activity.runOnUiThread(request::launch);
        } catch (RuntimeException failure) {
            complete("error");
        }
        return true;
    }

    public static synchronized String takeResultJSON() {
        String value = result;
        result = "";
        return value;
    }

    private static synchronized void complete(String status) {
        result = "{\"status\":\"" + status + "\"}";
        busy = false;
    }

    private static void writeDocument(ContentResolver resolver, Uri uri, String payload) {
        try {
            byte[] contents = payload.getBytes(StandardCharsets.UTF_8);
            try (OutputStream output = resolver.openOutputStream(uri, "wt")) {
                if (output == null) throw new IOException("Backup document could not be opened");
                output.write(contents);
            }
        } catch (IOException | RuntimeException | OutOfMemoryError failure) {
            complete("error");
            return;
        }
        complete("saved");
    }

    private static final class Request implements LifecycleEventObserver {
        private final ComponentActivity activity;
        private final String payload;
        private final String filename;
        private ActivityResultLauncher<String> launcher;
        private boolean waiting = true;

        Request(ComponentActivity activity, String payload, String filename) {
            this.activity = activity;
            this.payload = payload;
            this.filename = filename;
        }

        void launch() {
            if (activity.isFinishing() || activity.isDestroyed()) {
                if (stopWaiting()) complete("cancelled");
                return;
            }
            try {
                activity.getLifecycle().addObserver(this);
                launcher = activity.getActivityResultRegistry().register(
                    "aether-media-backup-" + UUID.randomUUID(), new CreateDocument("application/json"),
                    this::selected);
                launcher.launch(filename);
            } catch (RuntimeException failure) {
                if (stopWaiting()) complete("error");
            }
        }

        @Override
        public void onStateChanged(LifecycleOwner source, Lifecycle.Event event) {
            if (event == Lifecycle.Event.ON_DESTROY && stopWaiting()) complete("cancelled");
        }

        private boolean stopWaiting() {
            if (!waiting) return false;
            waiting = false;
            activity.getLifecycle().removeObserver(this);
            if (launcher != null) launcher.unregister();
            return true;
        }

        private void selected(Uri uri) {
            if (!stopWaiting()) return;
            if (uri == null) {
                complete("cancelled");
                return;
            }
            if (!ContentResolver.SCHEME_CONTENT.equals(uri.getScheme())) {
                complete("error");
                return;
            }
            try {
                ContentResolver resolver = activity.getApplicationContext().getContentResolver();
                String json = payload;
                new Thread(() -> writeDocument(resolver, uri, json), "aether-media-backup").start();
            } catch (RuntimeException | OutOfMemoryError failure) {
                complete("error");
            }
        }
    }
}
