package org.aether.unity;

import android.app.Activity;
import android.app.Fragment;
import android.content.*;
import android.os.Bundle;
import java.io.*;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.Collections;
import java.util.UUID;

public final class UnityLauncher extends Fragment {
    private static final int PLAY = 1;
    static final String CLOSE = "org.aether.unity.CLOSE";
    private String state;
    public static boolean supported(Context context, String version) {
        return target(context, version, false) != null;
    }
    static String target(Context context, String version, boolean il2cpp) {
        if (version == null || !version.matches("[0-9]+\\.[0-9]+\\.[0-9]+f[0-9]+(?:c[0-9]+)?")) return null;
        try {
            String name = GameImport.assetText(context.getAssets(),
                    "aether-unity/" + version + (il2cpp ? "/il2cpp-sdk" : "/mono"));
            if (!name.matches("[0-9]+\\.[0-9]+\\.[0-9]+f[0-9]+")) return null;
            try (InputStream stream = context.getAssets().open("aether-unity/" + name + "/pack-id")) {
                return stream.read() != -1 ? name : null;
            }
        } catch (IOException error) { return null; }
    }
    public static String versions(Context context) { return versionsFor(context, false); }
    public static String il2cppVersions(Context context) { return versionsFor(context, true); }
    private static String versionsFor(Context context, boolean il2cpp) {
        try {
            String[] entries = context.getAssets().list("aether-unity");
            if (entries == null) return "";
            ArrayList<String> available = new ArrayList<>();
            for (String entry : entries) {
                if (target(context, entry, il2cpp) != null) available.add(entry);
            }
            Collections.sort(available);
            StringBuilder out = new StringBuilder();
            for (int i = 0; i < available.size(); ++i) {
                if (i > 0) out.append('\n');
                out.append(available.get(i));
            }
            return out.toString();
        } catch (IOException error) {
            return "";
        }
    }
    public static UnityControls open(Activity library, String data, String version, String cache, String saves) {
        File status = new File(cache,"session-" + UUID.randomUUID());
        UnityControls controls = new UnityControls(status.getPath());
        library.runOnUiThread(() -> {
            try {
                GameImport.mkdir(status.getParentFile());
                Files.write(status.toPath(), "preparing".getBytes(StandardCharsets.UTF_8));
                UnityLauncher launcher = new UnityLauncher();
                launcher.state = status.getPath();
                library.getFragmentManager().beginTransaction().add(launcher,"unity-"+status.getName()).commitAllowingStateLoss();
                library.getFragmentManager().executePendingTransactions();
                Intent intent = new Intent(library,UnityGameActivity.class);
                intent.putExtra("controls", controls.receiver);
                intent.putExtra("data",data).putExtra("version",version).putExtra("saves",saves).putExtra("state",status.getPath());
                launcher.startActivityForResult(intent,PLAY);
            } catch (RuntimeException | IOException e) {
                try { Files.write(status.toPath(), ("error\n"+e).getBytes(StandardCharsets.UTF_8)); } catch (IOException ignored) {}
            }
        });
        return controls;
    }
    public static void close(Activity library, String state) {
        library.sendBroadcast(new Intent(CLOSE).setPackage(library.getPackageName()).putExtra("state",state));
    }
    @Override public void onCreate(Bundle saved) { super.onCreate(saved); if (saved!=null) state=saved.getString("state"); }
    @Override public void onSaveInstanceState(Bundle saved) { super.onSaveInstanceState(saved); saved.putString("state",state); }
    @Override public void onActivityResult(int request,int result,Intent data) {
        if (request!=PLAY || state==null) return;
        File file=new File(state);
        try {
            String last=file.isFile()?new String(Files.readAllBytes(file.toPath()),StandardCharsets.UTF_8):"";
            if (last.equals("running") || last.equals("preparing")) {
                String status = result == Activity.RESULT_OK ? "closed" : "error\nThe Android Unity player exited unexpectedly.";
                File failure = new File(state + ".error");
                if (result != Activity.RESULT_OK && failure.isFile() && failure.length() > 0 && failure.length() <= 65536)
                    status = "error\n" + new String(Files.readAllBytes(failure.toPath()), StandardCharsets.UTF_8).trim();
                Files.write(file.toPath(), status.getBytes(StandardCharsets.UTF_8));
                Files.deleteIfExists(failure.toPath());
            }
        } catch(IOException ignored) {}
        if (isAdded()) getFragmentManager().beginTransaction().remove(this).commitAllowingStateLoss();
    }
}
