package org.aether.renpy;

import android.app.AlertDialog;
import android.content.Intent;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.Process;
import android.os.SystemClock;
import android.util.Log;
import android.view.KeyEvent;
import android.view.View;
import android.view.WindowManager;
import android.widget.FrameLayout;
import org.json.JSONObject;
import org.renpy.android.PythonSDLActivity;

import java.io.File;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/** A dedicated SDL window in the app's private Ren'Py process. */
public final class FlutterRenpyActivity extends PythonSDLActivity {
    private final Handler main = new Handler(Looper.getMainLooper());
    private final ExecutorService worker = Executors.newSingleThreadExecutor();
    private RenpyHost host;
    private FlutterRenpyControls controls;
    private File stateFile;
    private long firstFrameMillis = -1;
    private long launchedAt;
    private long foregroundSince = -1;
    private long startupForegroundMillis;
    private long playedMillis;
    private boolean foreground;

    @Override public void onCreate(Bundle state) {
        super.onCreate(state);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_FULLSCREEN);
        launchedAt = SystemClock.elapsedRealtime();
        if (mBrokenLibraries) {
            finishSession("player_unavailable");
            return;
        }
        worker.execute(this::prepare);
    }

    private void prepare() {
        try {
            String sdk = RenpyHost.prepareRuntime(this);
            if (sdk.isEmpty()) throw new IllegalStateException(RenpyHost.getPreparationError());
            Intent request = getIntent();
            File session = new File(request.getStringExtra("session"));
            for (String name : new String[]{"state.json", "command.json", "command.tmp"}) {
                Files.deleteIfExists(new File(session, name).toPath());
            }
            for (String name : new String[]{"embedded.py", "host.py", "overlay.rpy"}) {
                try (InputStream asset = getAssets().open("aether_renpy_host/" + name)) {
                    Files.copy(asset, new File(session, name).toPath(), StandardCopyOption.REPLACE_EXISTING);
                }
            }
            File manifest = new File(session, "manifest.json");
            JSONObject config = new JSONObject()
                .put("sdk", sdk)
                .put("root", request.getStringExtra("root"))
                .put("game", request.getStringExtra("game"))
                .put("saves", request.getStringExtra("saves"))
                .put("ui_font", request.getStringExtra("font"))
                .put("embedded", true)
                .put("forward_input", false);
            Files.write(manifest.toPath(), config.toString().getBytes(StandardCharsets.UTF_8));
            main.post(() -> {
                if (isFinishing() || isDestroyed()) return;
                stateFile = new File(session, "state.json");
                host = RenpyHost.create(this, sdk, manifest.getPath(), new File(session, "embedded.py").getPath());
                poll();
            });
        } catch (Exception error) {
            Log.e("AetherRenpy", "Could not prepare the Flutter Ren'Py session", error);
            main.post(() -> finishSession("session_unavailable"));
        }
    }

    private void poll() {
        if (isFinishing() || isDestroyed()) return;
        String error = host.getError();
        if (!error.isEmpty()) {
            Log.e("AetherRenpy", error);
            finishSession("session_unavailable");
            return;
        }
        try {
            if (stateFile.isFile()) {
                JSONObject state = new JSONObject(new String(Files.readAllBytes(stateFile.toPath()), StandardCharsets.UTF_8));
                switch (state.optString("phase")) {
                    case "ready":
                        if (firstFrameMillis < 0) {
                            long now = SystemClock.elapsedRealtime();
                            firstFrameMillis = now - launchedAt;
                            if (foreground) foregroundSince = now;
                            attachControls();
                        }
                        break;
                    case "exited":
                        finishSession(null);
                        return;
                    case "error":
                        Log.e("AetherRenpy", state.optString("error"));
                        finishSession("session_unavailable");
                        return;
                }
            }
        } catch (Exception failure) {
            Log.w("AetherRenpy", "Could not read the session state", failure);
        }
        if (firstFrameMillis < 0 && foreground && startupForegroundMillis + foregroundElapsed() > 45_000) {
            finishSession("startup_timeout");
        } else {
            main.postDelayed(this::poll, 100);
        }
    }

    @Override public void onResume() {
        super.onResume();
        foreground = true;
        foregroundSince = SystemClock.elapsedRealtime();
    }

    @Override public void onPause() {
        foreground = false;
        dismissControlsInput();
        checkpoint();
        super.onPause();
    }

    @Override public void onWindowFocusChanged(boolean focused) {
        if (!focused && controls != null) controls.releaseKeys();
        super.onWindowFocusChanged(focused);
    }

    private void attachControls() {
        if (!getIntent().getBooleanExtra(FlutterRenpyControls.VISIBLE_EXTRA, false)) return;
        View content = getRenpyContent();
        if (!(content instanceof FrameLayout)) return;
        controls = new FlutterRenpyControls(this, (FrameLayout) content, host,
            () -> foreground && !isFinishing() && !isDestroyed());
    }

    private void dismissControlsInput() {
        if (controls != null) {
            controls.releaseKeys();
            controls.dismissTextDialog();
        }
    }

    private long foregroundElapsed() {
        return foregroundSince < 0 ? 0 : SystemClock.elapsedRealtime() - foregroundSince;
    }

    private void checkpoint() {
        long elapsed = foregroundElapsed();
        if (firstFrameMillis < 0) startupForegroundMillis += elapsed;
        else playedMillis += elapsed;
        foregroundSince = -1;
    }

    @Override public void onBackPressed() {
        if (controls != null) {
            controls.releaseKeys();
            if (controls.dismissTextDialog()) return;
        }
        new AlertDialog.Builder(this)
            .setMessage("Return to the library?")
            .setNegativeButton(android.R.string.cancel, null)
            .setPositiveButton(android.R.string.ok, (dialog, which) -> finishSession(null))
            .show();
    }

    @Override public boolean dispatchKeyEvent(KeyEvent event) {
        // SDL consumes keyboard events at the Surface, including hardware Back.
        if (event.getKeyCode() == KeyEvent.KEYCODE_BACK) {
            if (event.getAction() == KeyEvent.ACTION_UP && !event.isCanceled()) onBackPressed();
            return true;
        }
        return super.dispatchKeyEvent(event);
    }

    private void finishSession(String error) {
        if (isFinishing() || isDestroyed()) return;
        dismissControlsInput();
        checkpoint();
        setResult(RESULT_OK, new Intent().putExtra("firstFrameMillis", firstFrameMillis)
            .putExtra("playSeconds", (int)(playedMillis / 1000)).putExtra("error", error));
        finish();
    }

    @Override public void onDestroy() {
        main.removeCallbacksAndMessages(null);
        worker.shutdownNow();
        if (controls != null) controls.dispose();
        if (host != null) host.close();
        super.onDestroy();
        // CPython remains initialized until this private process exits.
        if (!isChangingConfigurations()) Process.killProcess(Process.myPid());
    }
}
