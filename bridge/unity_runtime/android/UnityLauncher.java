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
        if (version == null || !version.matches("[0-9]+\\.[0-9]+\\.[0-9]+f[0-9]+")) return false;
        try (InputStream stream = context.getAssets().open("aether-unity/" + version + "/pack-id")) { return stream.read() != -1; }
        catch(IOException error) { return false; }
    }
    public static String versions(Context context) {
        try {
            String[] entries = context.getAssets().list("aether-unity");
            if (entries == null) return "";
            ArrayList<String> available = new ArrayList<>();
            for (String entry : entries) {
                if (supported(context, entry)) available.add(entry);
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
    public static String open(Activity library, String data, String version, String cache, String saves) {
        File status = new File(cache,"session-" + UUID.randomUUID());
        library.runOnUiThread(() -> {
            try {
                GameImport.mkdir(status.getParentFile());
                Files.write(status.toPath(), "preparing".getBytes(StandardCharsets.UTF_8));
                UnityLauncher launcher = new UnityLauncher();
                launcher.state = status.getPath();
                library.getFragmentManager().beginTransaction().add(launcher,"unity-"+status.getName()).commitAllowingStateLoss();
                library.getFragmentManager().executePendingTransactions();
                Intent intent = new Intent(library,UnityGameActivity.class);
                intent.putExtra("data",data).putExtra("version",version).putExtra("saves",saves).putExtra("state",status.getPath());
                // The Godot host changes the task from portrait to landscape when
                // opening a game. Starting Unity during that rotation makes
                // Android 17 relaunch both activities and can race Unity audio
                // teardown. Let the host finish its rotation first.
                library.getWindow().getDecorView().postDelayed(() -> {
                    if (launcher.isAdded()) launcher.startActivityForResult(intent,PLAY);
                }, 500);
            } catch (RuntimeException | IOException e) {
                try { Files.write(status.toPath(), ("error\n"+e).getBytes(StandardCharsets.UTF_8)); } catch (IOException ignored) {}
            }
        });
        return status.getPath();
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
                Files.write(file.toPath(), status.getBytes(StandardCharsets.UTF_8));
            }
        } catch(IOException ignored) {}
        if (isAdded()) getFragmentManager().beginTransaction().remove(this).commitAllowingStateLoss();
    }
}
