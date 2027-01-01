package org.aether.unity;

import android.app.Activity;
import android.content.Context;
import android.content.BroadcastReceiver;
import android.content.IntentFilter;
import android.content.Intent;
import android.content.pm.ActivityInfo;
import android.content.pm.ApplicationInfo;
import android.content.res.AssetManager;
import android.content.res.Configuration;
import android.os.*;
import android.system.Os;
import android.view.*;
import android.widget.FrameLayout;
import dalvik.system.DexClassLoader;
import java.io.*;
import java.lang.reflect.*;
import java.nio.channels.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.util.*;

/** Each engine runs in a separate Android process so Unity can shut down without killing the library. */
public final class UnityGameActivity extends Activity {
    private static final String CONTENT = "aether-unity/";
    private String assetPath;
    private ApplicationInfo playerInfo;
    private AssetManager gameAssets;
    private ClassLoader playerLoader;
    private Method updatePointer, updateWindow;
    private View player;
    private Object engine;
    private Integer desktopOrientation;
    private UnityControlsView controls;
    private UnityDesktopPointer desktopPointer;
    private boolean started, resumed, playerResumed, playerFocused, surfaceReady, failed;
    private File state;
    private BroadcastReceiver closeReceiver;
    private FileChannel lockChannel;
    private FileLock lock;

    @Override public void setRequestedOrientation(int requestedOrientation) {
        // PC builds have no mobile orientation policy. Some Android players
        // interpret the absent field as portrait after the first frame.
        if (desktopOrientation != null) requestedOrientation = desktopOrientation;
        // Unity 2020 repeats the manifest's landscape request after creating the
        // player. Android 17 can tear down the SurfaceView for this no-op request
        // and race Unity's audio/window callbacks during startup.
        if ((desktopOrientation != null || requestedOrientation == ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE) &&
            getRequestedOrientation() == requestedOrientation) return;
        // Android 8.0 disallows fixed orientation requests in translucent
        // activities. The library already selects landscape before launching.
        if (Build.VERSION.SDK_INT == 26 || (requestedOrientation == ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE &&
            getResources().getConfiguration().orientation == Configuration.ORIENTATION_LANDSCAPE)) return;
        super.setRequestedOrientation(requestedOrientation);
    }

    @Override public String getPackageCodePath() { return assetPath != null ? assetPath : super.getPackageCodePath(); }
    @Override public ApplicationInfo getApplicationInfo() { return playerInfo != null ? playerInfo : super.getApplicationInfo(); }
    @Override public AssetManager getAssets() { return gameAssets != null ? gameAssets : super.getAssets(); }
    @Override public ClassLoader getClassLoader() { return playerLoader != null ? playerLoader : super.getClassLoader(); }

    @Override protected void onCreate(Bundle previous) {
        requestWindowFeature(Window.FEATURE_NO_TITLE);
        super.onCreate(previous);
        getWindow().setFlags(WindowManager.LayoutParams.FLAG_FULLSCREEN, WindowManager.LayoutParams.FLAG_FULLSCREEN);
        if (Build.VERSION.SDK_INT >= 30) getWindow().setDecorFitsSystemWindows(false);
        getWindow().getDecorView().post(this::immersive);
        Intent intent = getIntent();
        String requested = intent.getStringExtra("version");
        if (intent.getStringExtra("state") == null || intent.getStringExtra("data") == null) { finish(); return; }
        state = new File(intent.getStringExtra("state"));
        boolean il2cpp = new File(intent.getStringExtra("data"), "il2cpp_data/Metadata/global-metadata.dat").isFile();
        String version = UnityLauncher.target(this, requested, il2cpp);
        if (version == null) { fail(new IOException("Missing Unity player for " + requested)); return; }
        Thread.UncaughtExceptionHandler previousHandler = Thread.getDefaultUncaughtExceptionHandler();
        Thread.setDefaultUncaughtExceptionHandler((thread, error) -> {
            write("error\n" + android.util.Log.getStackTraceString(error));
            if (previousHandler != null) previousHandler.uncaughtException(thread, error);
        });
        closeReceiver = new BroadcastReceiver() {
            @Override public void onReceive(Context context, Intent intent) {
                if (state.getPath().equals(intent.getStringExtra("state"))) finish();
            }
        };
        IntentFilter close = new IntentFilter(UnityLauncher.CLOSE);
        if (Build.VERSION.SDK_INT >= 33) registerReceiver(closeReceiver,close,Context.RECEIVER_NOT_EXPORTED);
        else registerReceiver(closeReceiver,close);
        // The library animates its normal launch card below this window until
        // startGame installs the Unity viewport. Back still cancels the import.
        getWindow().setBackgroundDrawableResource(android.R.color.transparent);
        AssetManager assets = super.getAssets();
        // Session state and the lock must survive system cache eviction.
        File legacy = state.getParentFile();
        File cacheDir = getCacheDir();
        new Thread(() -> {
            try {
                System.loadLibrary("emuimport");
                GameImport.mkdir(legacy);
                File base = GameImport.privateDirectory(cacheDir, "aether-unity");
                File games = GameImport.privateDirectory(base, "games");
                File cache = GameImport.privateDirectory(games, legacy.getParentFile().getName());
                lockChannel = new FileOutputStream(new File(legacy,"player.lock"),true).getChannel();
                lock = lockChannel.tryLock();
                if (lock == null) throw new IOException("This Unity import is already in use.");
                File source = new File(intent.getStringExtra("data")).getCanonicalFile();
                File saves = new File(intent.getStringExtra("saves")).getCanonicalFile();
                if (cache.getCanonicalFile().toPath().startsWith(source.toPath()) || saves.toPath().startsWith(source.toPath()))
                    throw new IOException("The Unity cache and save directory must be outside the source data.");
                android.app.ActivityManager manager = getSystemService(android.app.ActivityManager.class);
                boolean astc = (manager != null && manager.getDeviceConfigurationInfo().reqGlEsVersion >= 0x30002)
                    || getPackageManager().hasSystemFeature(android.content.pm.PackageManager.FEATURE_OPENGLES_EXTENSION_PACK);
                File root = prepareImport(assets, source, version, cache, saves, il2cpp, astc);
                File profile = il2cpp ? null : GameImport.profile(assets, base);
                GameImport.retireLegacy(getFilesDir(), legacy, source, saves, lock);
                if (il2cpp) GameImport.releaseOldAssets(getDataDir(), cache, source, saves, lock);
                String pack = CONTENT + version + "/";
                File code = new File(getCodeCacheDir(), "aether-unity/" + (il2cpp ? "native-" : "mono-") + GameImport.assetText(assets, pack + "pack-id"));
                File streams = GameImport.privateDirectory(cache, "bundles-" + GameImport.assetText(assets, pack + "pack-id") + (astc ? "-astc" : ""));
                GameImport.retireBundleVersions(cache, streams);
                Os.setenv("AETHER_UNITY_BUNDLE_CACHE", streams.getPath(), true);
                Os.setenv("AETHER_UNITY_STREAM_ASTC", astc ? "1" : "0", true);
                Os.setenv("AETHER_UNITY_STREAM_SOURCE", new File(source, "StreamingAssets").getPath(), true);
                GameImport.mkdir(code);
                File dex = new File(code, "player.jar");
                if (!dex.isFile()) {
                    File temp = new File(code,"player.tmp"); Files.deleteIfExists(temp.toPath());
                    GameImport.extractAsset(assets, pack + "player.jar", temp, true); GameImport.move(temp, dex);
                }
                File nativeDir = new File(super.getApplicationInfo().nativeLibraryDir);
                File libraries = new File(code,"lib"); GameImport.mkdir(libraries);
                String generation = libraryTag(version);
                for (String name : new String[]{"main", "unity", "il2cpp", "emuimport", "aetherunitycompat"}) {
                    String staged = name.equals("main") || name.equals("unity") ? "aetherunity" + generation + name : name;
                    if (il2cpp && name.equals("il2cpp")) staged = "aetherunityil2cpp";
                    File link = new File(libraries, "lib" + name + ".so");
                    File library = new File(nativeDir,"lib" + staged + ".so");
                    if (!library.isFile()) throw new IOException("Missing bundled player library " + library.getName());
                    if (Files.isSymbolicLink(link.toPath()) && !Files.readSymbolicLink(link.toPath()).equals(library.toPath())) Files.delete(link.toPath());
                    if (!Files.isSymbolicLink(link.toPath())) Files.createSymbolicLink(link.toPath(),library.toPath());
                }
                File cubism = new File(nativeDir, "libLive2DCubismCore.so");
                if (cubism.isFile()) {
                    File link = new File(libraries, "libLive2DCubismCore.so");
                    if (Files.isSymbolicLink(link.toPath()) && !Files.readSymbolicLink(link.toPath()).equals(cubism.toPath())) Files.delete(link.toPath());
                    if (!Files.isSymbolicLink(link.toPath())) Files.createSymbolicLink(link.toPath(), cubism.toPath());
                }
                runOnUiThread(() -> {
                    if (isFinishing() || isDestroyed()) return;
                    try {
                        startGame(root, saves, dex, libraries, il2cpp ? source : null, version, profile);
                    } catch (Throwable error) { fail(error); }
                });
            } catch (Throwable e) { runOnUiThread(() -> fail(e)); }
        }, "Unity import").start();
    }
    private File prepareImport(AssetManager assets, File source, String version, File cache,
                               File saves, boolean il2cpp, boolean astc) throws Exception {
        android.os.storage.StorageManager storage = getSystemService(android.os.storage.StorageManager.class);
        // Android can reclaim a cache while a large texture is being encoded.
        // Treat one game as a group. Retry once only if the OS removed our
        // marker, never for an incompatible source or an ordinary I/O error.
        for (int attempt = 0; ; ++attempt) {
            GameImport.mkdir(cache);
            if (storage != null) {
                try { storage.setCacheBehaviorGroup(cache, true); }
                catch (IOException | UnsupportedOperationException unavailable) {
                    // Inventory checks also cover volumes without cache groups.
                }
            }
            Path marker = cache.toPath().resolve(".importing");
            Files.deleteIfExists(marker);
            Files.createFile(marker);
            try {
                File root = GameImport.prepare(assets, source, version, cache, saves, il2cpp, astc);
                if (Files.exists(marker) && new File(root, "data.apk").isFile()) return root;
                if (Files.isDirectory(root.toPath(), LinkOption.NOFOLLOW_LINKS))
                    Files.deleteIfExists(root.toPath().resolve("source-index"));
                throw new IOException("Android reclaimed Unity resources during import. Free some space and try again.");
            } catch (IOException error) {
                if (attempt != 0 || Files.exists(marker)) throw error;
                android.util.Log.w("AetherUnity", "Android reclaimed a Unity import. Rebuilding once.");
            } finally {
                Files.deleteIfExists(marker);
            }
        }
    }

    private void startGame(File root, File saves, File dex, File libraries,
                           File scriptSource, String version, File profile) throws Exception {
        assetPath = new File(root,"data.apk").getCanonicalPath();
        ApplicationInfo info = new ApplicationInfo(super.getApplicationInfo());
        info.sourceDir = info.publicSourceDir = assetPath;
        List<String> splits = new ArrayList<>();
        for (File file : GameImport.list(root)) {
            if (file.getName().matches("stream-[0-9]+[.]apk") &&
                    Files.isRegularFile(file.toPath(), LinkOption.NOFOLLOW_LINKS)) splits.add(file.getPath());
        }
        info.splitSourceDirs = info.splitPublicSourceDirs = splits.isEmpty() ? null : splits.toArray(new String[0]);
        info.nativeLibraryDir = libraries.getPath(); playerInfo = info;
        if (Build.VERSION.SDK_INT >= 30) attachAssets(splits);
        else gameAssets = getPackageManager().getResourcesForApplication(info).getAssets();
        Os.setenv("HOME", saves.getPath(),true);
        Os.setenv("LANG", Locale.getDefault().toLanguageTag(),true);
        File config = new File(saves,"config");
        if (new File(root,"CatSystem").isDirectory()) {
            GameImport.prepareCatSystemConfig(config, new File(root,"Game_Data"));
        }
        Os.setenv("XDG_CONFIG_HOME", config.getPath(),true);
        Os.setenv("XDG_DATA_HOME", new File(saves,"data").getPath(),true);
        playerLoader = new DexClassLoader(dex.getPath(), dex.getParent(), libraries.getPath(), super.getClassLoader()) {
            @Override public String findLibrary(String name) {
                File selected = new File(libraries,System.mapLibraryName(name));
                return selected.isFile() ? selected.getAbsolutePath() : super.findLibrary(name);
            }
        };
        // The stock Java player creates UnityMain from this thread. Native JNI
        // callbacks use its context loader to resolve the versioned Java helpers.
        Thread.currentThread().setContextClassLoader(playerLoader);
        File data = new File(root,"Game_Data");
        Class<?> bridge;
        File display = new File(root, "display.json");
        org.json.JSONObject size = display.isFile()
            ? new org.json.JSONObject(new String(Files.readAllBytes(display.toPath()), StandardCharsets.UTF_8))
            : new org.json.JSONObject();
        int width = scriptSource == null ? size.optInt("width") : 0;
        int height = scriptSource == null ? size.optInt("height") : 0;
        boolean fixedWindow = width > 0 && height > 0;
        final double aspect = UnityViewport.aspect(size.optDouble("aspect", Double.NaN));
        if (scriptSource != null) {
            desktopOrientation = aspect < 1.0
                ? ActivityInfo.SCREEN_ORIENTATION_PORTRAIT : ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE;
        } else if (fixedWindow && width != height) {
            desktopOrientation = width < height
                ? ActivityInfo.SCREEN_ORIENTATION_PORTRAIT : ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE;
        }
        if (desktopOrientation != null) setRequestedOrientation(desktopOrientation);
        if (scriptSource != null) {
            File temp = new File(root, "Temp");
            GameImport.mkdir(temp);
            Os.setenv("AETHER_UNITY_IL2CPP_DATA", scriptSource.getPath(), true);
            Os.setenv("AETHER_UNITY_IL2CPP_OVERLAY", data.getPath(), true);
            Os.setenv("AETHER_UNITY_IL2CPP_SDK", version, true);
            Os.setenv("AETHER_UNITY_IL2CPP_TEMP", temp.getPath(), true);
            File failure = new File(state.getPath() + ".error");
            Os.setenv("AETHER_UNITY_IL2CPP_ERROR_FILE", failure.getPath(), true);
            // The library survives a fatal error in this dedicated process.
            Os.setenv("AETHER_UNITY_IL2CPP_HELPER", "1", true);
            Os.setenv("EMU_APPLE_SAVE_ROOT", saves.getPath(), true);
            bridge = Class.forName("org.aetherkiri.unity.IL2CPPPlayer", true, playerLoader);
            engine = bridge.getMethod("create", Activity.class).invoke(null, this);
        } else {
            // Some Windows scripts strip file:/// before using System.IO.
            // Match the path spelling returned by Application.streamingAssetsPath.
            Os.setenv("AETHER_UNITY_IMPORT_ROOT", root.getPath(), true);
            bridge = Class.forName("org.aetherkiri.unity.LegacyPlayerActivity",true,playerLoader);
            updatePointer = bridge.getMethod("updatePointer", int.class, int.class);
            updateWindow = bridge.getMethod("updateWindow", int.class, int.class, boolean.class, boolean.class);
            File plugins = new File(data,"Plugins");
            String[] aliases = GameImport.mediaPlugins(plugins);
            String effekseer = GameImport.usesEffekseer160b(plugins)
                    ? new File(super.getApplicationInfo().nativeLibraryDir, "libaethereffekseer.so").getPath() : null;
            engine = bridge.getMethod("create",Activity.class,String.class,String.class,String.class,String[].class,String.class,String.class)
                .invoke(null,this,profile.getPath(),new File(data,"Managed").getPath(),saves.getPath(),aliases,
                        new File(libraries,"libaetherunitycompat.so").getPath(),effekseer);
        }
        if (scriptSource == null && new File(root, "desktop-pointer").isFile())
            desktopPointer = new UnityDesktopPointer(bridge);
        player = engine instanceof View ? (View)engine : (View)engine.getClass().getMethod("getFrameLayout").invoke(engine);
        SurfaceView unitySurface = findSurfaceView(player);
        if (unitySurface != null) {
            unitySurface.getHolder().addCallback(new SurfaceHolder.Callback() {
                @Override public void surfaceCreated(SurfaceHolder holder) {}
                @Override public void surfaceChanged(SurfaceHolder holder, int format, int width, int height) {
                    surfaceReady = width > 0 && height > 0 && holder.getSurface().isValid();
                    window();
                }
                @Override public void surfaceDestroyed(SurfaceHolder holder) {
                    surfaceReady = false;
                }
            });
        } else {
            // Some SDK versions manage their own surface after the view is attached.
            surfaceReady = true;
        }
        FrameLayout viewport = new FrameLayout(this) {
            @Override public WindowInsets onApplyWindowInsets(WindowInsets insets) {
                // A windowed desktop game can restore the status bar after
                // the first frame, long after the activity gained focus.
                if (Build.VERSION.SDK_INT >= 30 && hasWindowFocus() &&
                        insets.isVisible(WindowInsets.Type.statusBars())) post(UnityGameActivity.this::immersive);
                return super.onApplyWindowInsets(insets);
            }
            @Override protected void onMeasure(int widthSpec, int heightSpec) {
                if (scriptSource == null || MeasureSpec.getMode(widthSpec) != MeasureSpec.EXACTLY ||
                        MeasureSpec.getMode(heightSpec) != MeasureSpec.EXACTLY) {
                    super.onMeasure(widthSpec, heightSpec);
                    return;
                }
                // Measure the player itself, including its SurfaceView. A
                // stretched surface would also misalign Android touch input.
                int w = MeasureSpec.getSize(widthSpec), h = MeasureSpec.getSize(heightSpec);
                UnityViewport fit = UnityViewport.fit(w, h, aspect);
                player.measure(MeasureSpec.makeMeasureSpec(fit.width, MeasureSpec.EXACTLY),
                               MeasureSpec.makeMeasureSpec(fit.height, MeasureSpec.EXACTLY));
                setMeasuredDimension(w, h);
            }
            @Override public boolean dispatchTouchEvent(MotionEvent event) {
                if (updatePointer == null) return super.dispatchTouchEvent(event);
                float x = (event.getX() - player.getX() - player.getPivotX()) / player.getScaleX() + player.getPivotX();
                float y = (event.getY() - player.getY() - player.getPivotY()) / player.getScaleY() + player.getPivotY();
                try {
                    updatePointer.invoke(null, (int)x, (int)y);
                    if (desktopPointer != null && desktopPointer.dispatch(event, x, y, player)) return true;
                }
                catch (ReflectiveOperationException error) { fail(error); }
                return super.dispatchTouchEvent(event);
            }
        };
        viewport.setBackgroundColor(android.graphics.Color.BLACK);
        if (fixedWindow) {
            // Scale the whole view so Android also transforms touch events into
            // the game's logical coordinates. Keep the surface centered.
            viewport.setClickable(true); // Absorb touches in the letterbox outside Unity.
            viewport.addView(player, new FrameLayout.LayoutParams(width, height, Gravity.CENTER));
            viewport.addOnLayoutChangeListener((v,l,t,r,b,ol,ot,or_,ob) -> {
                float scale = Math.min((float)(r-l) / width, (float)(b-t) / height);
                player.setScaleX(scale);
                player.setScaleY(scale);
            });
        } else if (scriptSource != null) {
            viewport.setClickable(true);
            viewport.addView(player, new FrameLayout.LayoutParams(
                    FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT, Gravity.CENTER));
        } else {
            viewport.addView(player);
        }
        setContentView(viewport);
        viewport.post(this::immersive);
        Messenger host = getIntent().getParcelableExtra("controls");
        if (host != null) {
            controls = new UnityControlsView(this, player, bridge, host, updatePointer);
            addContentView(controls, new ViewGroup.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        }
        player.requestFocus();
        player.addOnLayoutChangeListener((v,l,t,r,b,ol,ot,or_,ob) -> window());
        // Import runs after the Activity lifecycle has usually reached RESUMED.
        // Replay the callbacks that the player missed while it was being prepared.
        if (started) callIfPresent("start");
        window();
    }
    @android.annotation.TargetApi(30) private void attachAssets(List<String> splits) throws IOException {
        android.content.res.loader.ResourcesLoader loader = new android.content.res.loader.ResourcesLoader();
        List<String> archives = new ArrayList<>(splits);
        archives.add(assetPath);
        for (String archive : archives) {
            try (ParcelFileDescriptor fd = ParcelFileDescriptor.open(new File(archive), ParcelFileDescriptor.MODE_READ_ONLY)) {
                loader.addProvider(android.content.res.loader.ResourcesProvider.loadFromApk(fd));
            }
        }
        getApplicationContext().getResources().addLoaders(loader); super.getResources().addLoaders(loader);
        gameAssets = super.getAssets();
    }
    private SurfaceView findSurfaceView(View root) {
        if (root instanceof SurfaceView) return (SurfaceView)root;
        if (root instanceof ViewGroup) {
            ViewGroup group = (ViewGroup)root;
            for (int i = 0; i < group.getChildCount(); ++i) {
                SurfaceView surface = findSurfaceView(group.getChildAt(i));
                if (surface != null) return surface;
            }
        }
        return null;
    }
    private void write(String value) {
        if (state == null) return;
        try { File temp=new File(state.getPath()+".tmp"); Files.write(temp.toPath(),value.getBytes(StandardCharsets.UTF_8)); GameImport.move(temp,state); }
        catch (IOException error) { android.util.Log.e("AetherUnity","Cannot update session",error); }
    }
    private void fail(Throwable error) {
        if (failed || isFinishing() || isDestroyed()) return;
        failed = true;
        while (error instanceof InvocationTargetException && error.getCause()!=null) error=error.getCause();
        android.util.Log.e("AetherUnity","Player failed",error); write("error\n"+error); finish();
    }
    private Object call(String name, Class<?> type, Object value) {
        if (player == null) return null;
        try { return engine.getClass().getMethod(name,type).invoke(engine,value); } catch (ReflectiveOperationException e) { fail(e); return null; }
    }
    private static String libraryTag(String version) {
        if ("2017.4.8f1".equals(version)) return "2017";
        if ("2018.2.19f1".equals(version)) return "2018";
        int patch = version.indexOf('f');
        return (patch > 0 ? version.substring(0, patch) : version).replace('.', '_');
    }
    private void call(String name) {
        if (player == null) return;
        try { engine.getClass().getMethod(name).invoke(engine); } catch (ReflectiveOperationException e) { fail(e); }
    }
    private void callIfPresent(String name) {
        if (player == null) return;
        try {
            engine.getClass().getMethod(name).invoke(engine);
        } catch (NoSuchMethodException ignored) {
        } catch (ReflectiveOperationException e) {
            fail(e);
        }
    }
    // Unity can reset the system UI flags when it installs its own view
    // or when focus returns from an overlay. Let edge swipes reveal them.
    private void immersive() {
        if (isFinishing() || isDestroyed()) return;
        Window window = getWindow();
        if ((window.getAttributes().flags & WindowManager.LayoutParams.FLAG_FULLSCREEN) == 0)
            window.addFlags(WindowManager.LayoutParams.FLAG_FULLSCREEN);
        if (Build.VERSION.SDK_INT >= 30) {
            WindowInsetsController controller = window.getDecorView().getWindowInsetsController();
            if (controller != null) {
                controller.setSystemBarsBehavior(WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE);
                controller.hide(WindowInsets.Type.systemBars());
            }
        } else {
            window.getDecorView().setSystemUiVisibility(View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY |
                View.SYSTEM_UI_FLAG_FULLSCREEN | View.SYSTEM_UI_FLAG_HIDE_NAVIGATION |
                View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION | View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN |
                View.SYSTEM_UI_FLAG_LAYOUT_STABLE);
        }
    }

    private void window() {
        if (player == null || failed || isFinishing() || isDestroyed()) return;
        boolean focused = hasWindowFocus();
        try { if (updateWindow != null) updateWindow.invoke(null,player.getWidth(),player.getHeight(),resumed,focused); }
        catch (ReflectiveOperationException e) { fail(e); return; }

        // Import can finish after both onResume and the initial focus event.
        // UnityPlayer queues native resume/pause on UnityMain.
        if (!playerResumed && resumed && focused && surfaceReady && player.getWidth() > 0 && player.getHeight() > 0) {
            playerResumed = true;
            call("resume");
            if (failed) return;
        }
        if (playerResumed && playerFocused != focused) {
            playerFocused = focused;
            call("windowFocusChanged", boolean.class, focused);
            if (focused && !failed) {
                player.post(this::immersive);
                write("running");
            }
        }
    }
    @Override protected void onStart() { super.onStart(); started=true; callIfPresent("start"); }
    @Override protected void onStop() { started=false; callIfPresent("stop"); super.onStop(); }
    @Override protected void onResume() { super.onResume(); resumed=true; window(); }
    @Override protected void onPause() {
        resumed=false;
        if (controls != null) controls.reset();
        if (desktopPointer != null) desktopPointer.reset();
        if (playerResumed) {
            if (playerFocused) call("windowFocusChanged",boolean.class,false);
            playerFocused=false;
            playerResumed=false;
            call("pause");
        }
        window();
        super.onPause();
    }
    @Override public void onWindowFocusChanged(boolean focus) {
        super.onWindowFocusChanged(focus);
        if (!focus && controls != null) controls.reset();
        if (!focus && desktopPointer != null) desktopPointer.reset();
        window();
    }
    @Override public void onConfigurationChanged(Configuration config) { super.onConfigurationChanged(config); call("configurationChanged",Configuration.class,config); }
    @Override public void onLowMemory() { super.onLowMemory(); callIfPresent("lowMemory"); }
    @Override public void onTrimMemory(int level) { super.onTrimMemory(level); if (level==TRIM_MEMORY_RUNNING_CRITICAL) callIfPresent("lowMemory"); }
    @Override public boolean onTouchEvent(MotionEvent e) { return player == null ? super.onTouchEvent(e) : Boolean.TRUE.equals(call("injectEvent",InputEvent.class,e)); }
    @Override public boolean onKeyDown(int key, KeyEvent e) { return player == null || key == KeyEvent.KEYCODE_BACK ? super.onKeyDown(key,e) : Boolean.TRUE.equals(call("injectEvent",InputEvent.class,e)); }
    @Override public boolean onKeyUp(int key, KeyEvent e) { return player == null || key == KeyEvent.KEYCODE_BACK ? super.onKeyUp(key,e) : Boolean.TRUE.equals(call("injectEvent",InputEvent.class,e)); }
    @Override public void onBackPressed() { finish(); }
    @Override public void finish() {
        // The parent can receive its result before onDestroy or after Unity
        // tears down this process during onPause. Publish a clean exit first.
        if (!failed) {
            write("closed");
            setResult(RESULT_OK);
        }
        super.finish();
    }
    @Override protected void onDestroy() {
        if (closeReceiver != null) unregisterReceiver(closeReceiver);
        if (!failed) write("closed");
        try { if (lock!=null) lock.release(); if (lockChannel!=null) lockChannel.close(); } catch(IOException ignored) {}
        super.onDestroy();
        // Unity's legacy quit also terminates the process. Only this dedicated Activity lives here.
        if (player!=null) callIfPresent(engine instanceof View ? "quit" : "destroy");
        android.os.Process.killProcess(android.os.Process.myPid());
    }
}
