package org.aether.unity;

import android.app.Activity;
import android.content.Context;
import android.content.BroadcastReceiver;
import android.content.IntentFilter;
import android.content.Intent;
import android.content.pm.ApplicationInfo;
import android.content.res.AssetManager;
import android.content.res.Configuration;
import android.os.*;
import android.system.Os;
import android.view.*;
import android.widget.TextView;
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
    private boolean started, resumed, playerResumed, failed, handingOff, firstWindowFocused;
    private static final long RESUME_DELAY_MS = 750;
    private Prepared prepared;

    private static final class Prepared {
        final File root, saves, dex, libraries;
        final FileChannel channel;
        final FileLock lock;

        Prepared(File root, File saves, File dex, File libraries, FileChannel channel, FileLock lock) {
            this.root = root;
            this.saves = saves;
            this.dex = dex;
            this.libraries = libraries;
            this.channel = channel;
            this.lock = lock;
        }
    }

    @Override public Object onRetainNonConfigurationInstance() { return handingOff ? prepared : null; }
    private File state;
    private BroadcastReceiver closeReceiver;
    private FileChannel lockChannel;
    private FileLock lock;

    @Override public void setRequestedOrientation(int requestedOrientation) {
        // Unity 2020 repeats the manifest's landscape request after creating the
        // player. Android 17 can tear down the SurfaceView for this no-op request
        // and race Unity's audio/window callbacks during startup.
        if (requestedOrientation == android.content.pm.ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE &&
            getRequestedOrientation() == requestedOrientation) return;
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
        Intent intent = getIntent();
        String version = intent.getStringExtra("version");
        if (!UnityLauncher.supported(this, version) || intent.getStringExtra("state") == null) { finish(); return; }
        state = new File(intent.getStringExtra("state"));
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
        Prepared retained = (Prepared) getLastNonConfigurationInstance();
        if (retained != null) {
            lockChannel = retained.channel;
            lock = retained.lock;
            try { startGame(retained.root, retained.saves, retained.dex, retained.libraries); }
            catch (Throwable error) { fail(error); }
            return;
        }
        TextView status = new TextView(this);
        status.setText("Preparing Unity game…"); status.setGravity(Gravity.CENTER); setContentView(status);
        AssetManager assets = super.getAssets();
        File cache = state.getParentFile();
        new Thread(() -> {
            try {
                System.loadLibrary("emuimport");
                GameImport.mkdir(cache);
                lockChannel = new FileOutputStream(new File(cache,"player.lock"),true).getChannel();
                lock = lockChannel.tryLock();
                if (lock == null) throw new IOException("This Unity import is already in use.");
                File source = new File(intent.getStringExtra("data")).getCanonicalFile();
                File saves = new File(intent.getStringExtra("saves")).getCanonicalFile();
                if (cache.getCanonicalFile().toPath().startsWith(source.toPath()) || saves.toPath().startsWith(source.toPath()))
                    throw new IOException("The Unity cache and save directory must be outside the source data.");
                File root = GameImport.prepare(assets, source, version, cache, saves);
                String pack = CONTENT + version + "/";
                File code = new File(getCodeCacheDir(), "aether-unity/" + GameImport.assetText(assets, pack + "pack-id"));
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
                    prepared = new Prepared(root, saves, dex, libraries, lockChannel, lock);
                    try {
                        // The import completes after the initial status view is shown. Create
                        // the player on this Activity's main thread instead of recreating the
                        // Activity. Unity 2020 tears down its audio and SurfaceView state
                        // during recreate(), which can race Android 17 startup callbacks.
                        startGame(root, saves, dex, libraries);
                        prepared = null;
                    } catch (Throwable error) { fail(error); }
                });
            } catch (Throwable e) { runOnUiThread(() -> fail(e)); }
        }, "Unity import").start();
    }
    private void startGame(File root, File saves, File dex, File libraries) throws Exception {
        assetPath = new File(root,"data.apk").getCanonicalPath();
        ApplicationInfo info = new ApplicationInfo(super.getApplicationInfo());
        info.sourceDir = info.publicSourceDir = assetPath; info.splitSourceDirs = info.splitPublicSourceDirs = null;
        info.nativeLibraryDir = libraries.getPath(); playerInfo = info;
        if (Build.VERSION.SDK_INT >= 30) attachAssets();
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
        Class<?> bridge = Class.forName("org.aetherkiri.unity.LegacyPlayerActivity",true,playerLoader);
        updatePointer = bridge.getMethod("updatePointer", int.class, int.class);
        updateWindow = bridge.getMethod("updateWindow", int.class, int.class, boolean.class, boolean.class);
        File data = new File(root,"Game_Data");
        String[] aliases = GameImport.mediaPlugins(new File(data,"Plugins"));
        player = (View)bridge.getMethod("create",Activity.class,String.class,String.class,String.class,String[].class,String.class)
            .invoke(null,this,new File(root,"profile").getPath(),new File(data,"Managed").getPath(),saves.getPath(),aliases,
                    new File(libraries,"libaetherunitycompat.so").getPath());
        setContentView(player); player.requestFocus();
        player.addOnLayoutChangeListener((v,l,t,r,b,ol,ot,or_,ob) -> window());
        // Import runs after the Activity lifecycle has usually reached RESUMED.
        // Replay the callbacks that the player missed while it was being prepared.
        if (started) callIfPresent("start");
        scheduleResume();
        window();
        write("running");
    }
    @android.annotation.TargetApi(30) private void attachAssets() throws IOException {
        android.content.res.loader.ResourcesLoader loader = new android.content.res.loader.ResourcesLoader();
        try (ParcelFileDescriptor fd = ParcelFileDescriptor.open(new File(assetPath), ParcelFileDescriptor.MODE_READ_ONLY)) {
            loader.addProvider(android.content.res.loader.ResourcesProvider.loadFromApk(fd));
        }
        getApplicationContext().getResources().addLoaders(loader); super.getResources().addLoaders(loader);
        gameAssets = super.getAssets();
    }
    private void write(String value) {
        if (state == null) return;
        try { File temp=new File(state.getPath()+".tmp"); Files.write(temp.toPath(),value.getBytes(StandardCharsets.UTF_8)); GameImport.move(temp,state); }
        catch (IOException error) { android.util.Log.e("AetherUnity","Cannot update session",error); }
    }
    private void fail(Throwable error) {
        if (failed) return;
        failed = true;
        while (error instanceof InvocationTargetException && error.getCause()!=null) error=error.getCause();
        android.util.Log.e("AetherUnity","Player failed",error); write("error\n"+error); finish();
    }
    private Object call(String name, Class<?> type, Object value) {
        if (player == null) return null;
        try { return player.getClass().getMethod(name,type).invoke(player,value); } catch (ReflectiveOperationException e) { fail(e); return null; }
    }
    private static String libraryTag(String version) {
        if ("2017.4.8f1".equals(version)) return "2017";
        if ("2018.2.19f1".equals(version)) return "2018";
        int patch = version.indexOf('f');
        return (patch > 0 ? version.substring(0, patch) : version).replace('.', '_');
    }
    private void call(String name) {
        if (player == null) return;
        try { player.getClass().getMethod(name).invoke(player); } catch (ReflectiveOperationException e) { fail(e); }
    }
    private void callIfPresent(String name) {
        if (player == null) return;
        try {
            player.getClass().getMethod(name).invoke(player);
        } catch (NoSuchMethodException ignored) {
        } catch (ReflectiveOperationException e) {
            fail(e);
        }
    }
    private void scheduleResume() {
        if (player == null || !resumed || playerResumed) return;
        player.postDelayed(() -> {
            if (player == null || !resumed || playerResumed || isFinishing() || isDestroyed()) return;
            call("resume");
            playerResumed = true;
            window();
        }, RESUME_DELAY_MS);
    }
    private void window() {
        if (player == null) return;
        try { updateWindow.invoke(null,player.getWidth(),player.getHeight(),resumed,hasWindowFocus()); }
        catch (ReflectiveOperationException e) { fail(e); }
        // Android can retain window focus while preparing the Activity. Deliver
        // it after the delayed Unity resume and a real layout pass.
        if (!firstWindowFocused && playerResumed && resumed && player.getWidth() > 0 && player.hasWindowFocus()) {
            firstWindowFocused = true;
            player.postOnAnimation(() -> {
                if (resumed && player.hasWindowFocus()) call("windowFocusChanged", boolean.class, true);
                else firstWindowFocused = false;
            });
        }
    }
    @Override protected void onStart() { super.onStart(); started=true; callIfPresent("start"); }
    @Override protected void onStop() { started=false; callIfPresent("stop"); super.onStop(); }
    @Override protected void onResume() { super.onResume(); resumed=true; scheduleResume(); window(); }
    @Override protected void onPause() {
        resumed=false;
        if (playerResumed) { playerResumed=false; call("pause"); }
        window();
        super.onPause();
    }
    @Override public void onWindowFocusChanged(boolean focus) {
        super.onWindowFocusChanged(focus);
        if (!focus || playerResumed) call("windowFocusChanged",boolean.class,focus);
        window();
    }
    @Override public void onConfigurationChanged(Configuration config) { super.onConfigurationChanged(config); call("configurationChanged",Configuration.class,config); }
    @Override public void onLowMemory() { super.onLowMemory(); call("lowMemory"); }
    @Override public void onTrimMemory(int level) { super.onTrimMemory(level); if (level==TRIM_MEMORY_RUNNING_CRITICAL) call("lowMemory"); }
    @Override public boolean dispatchTouchEvent(MotionEvent event) {
        if (player != null) try { updatePointer.invoke(null,(int)event.getX(),(int)event.getY()); }
        catch (ReflectiveOperationException e) { fail(e); }
        return super.dispatchTouchEvent(event);
    }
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
        if (handingOff && isChangingConfigurations()) {
            super.onDestroy();
            return;
        }
        if (!failed) write("closed");
        try { if (lock!=null) lock.release(); if (lockChannel!=null) lockChannel.close(); } catch(IOException ignored) {}
        super.onDestroy();
        // Unity's legacy quit also terminates the process. Only this dedicated Activity lives here.
        if (player!=null) call("quit");
        android.os.Process.killProcess(android.os.Process.myPid());
    }
}
