package org.aether.unity;

import java.nio.file.*;
import java.util.Arrays;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;

/** Run on the host JVM with android.jar on the classpath. Uses synthetic data only. */
public final class GameImportTest {
    private static void check(boolean valid) {
        if (!valid) throw new AssertionError();
    }

    private static void verify(boolean il2cpp, boolean loose) throws Exception {
        Path root = Files.createTempDirectory("unity-apk-");
        try {
            Path data = Files.createDirectory(root.resolve("Game_Data"));
            Path source = Files.write(root.resolve("original.resS"), new byte[]{1, 2, 3, 4});
            Path stream = data.resolve("resources.assets.resS");
            Path link = data.resolve("audio.resource");
            Path scene = Files.write(data.resolve("resources.assets"), new byte[]{5});
            Path media = Files.createDirectory(data.resolve("StreamingAssets")).resolve("keep.resource");
            Files.write(media, new byte[]{6});
            if (loose) {
                Files.createSymbolicLink(stream, source);
                Files.createSymbolicLink(link, source);
            }
            // A converted ASTC file replaces the staging link before publication.
            Path encoded = Files.write(data.resolve("resources.assets.resS.aether-astc"), new byte[]{7, 8});
            Files.move(encoded, stream, StandardCopyOption.REPLACE_EXISTING);
            Path apk = root.resolve("data.apk");
            GameImport.writeDataApk(data.toFile(), apk.toFile(), il2cpp, loose, new byte[]{9});
            try (ZipFile zip = new ZipFile(apk.toFile())) {
                String base = "assets/bin/Data/";
                ZipEntry texture = zip.getEntry(base + "resources.assets.resS");
                check(texture.getMethod() == ZipEntry.STORED);
                check(Arrays.equals(zip.getInputStream(texture).readAllBytes(), new byte[]{7, 8}));
                check(zip.getEntry(base + "unity_app_guid").getSize() == 32);
                if (loose) check(zip.getEntry(base + "audio.resource").getSize() == 4);
            }
            check(Files.exists(stream) == (!il2cpp && !loose));
            check(!Files.exists(link, LinkOption.NOFOLLOW_LINKS));
            check(Files.exists(scene) == !il2cpp);
            check(Files.exists(media));
            check(Arrays.equals(Files.readAllBytes(source), new byte[]{1, 2, 3, 4}));
        } finally {
            GameImport.remove(root.toFile());
        }
    }

    public static void main(String[] args) throws Exception {
        verify(false, true);
        verify(false, false);
        verify(true, true);
        verify(true, false);
    }
}
