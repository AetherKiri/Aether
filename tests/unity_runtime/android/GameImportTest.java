package org.aether.unity;

import java.nio.file.*;
import java.nio.channels.FileChannel;
import java.nio.channels.FileLock;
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

    private static Path session(Path player, String suffix) throws Exception {
        Path dir = Files.createDirectory(player.resolve("aether-assets-" + suffix));
        Files.createFile(dir.resolve(".aether-session"));
        Files.createFile(dir.resolve("5-12.bundle.mobile-0"));
        Files.createFile(dir.resolve("memory-Vx3s2B"));
        return dir;
    }

    private static void verifyReleasedAssets() throws Exception {
        Path root = Files.createTempDirectory("unity-private");
        try {
            Path home = Files.createDirectory(root.resolve("app"));
            Path cache = Files.createDirectory(home.resolve("cache"));
            Path player = Files.createDirectory(cache.resolve("Player"));
            Path game = Files.createDirectory(home.resolve("Game_Data"));
            Path saves = Files.createDirectory(home.resolve("saves"));
            Path original = Files.write(game.resolve("5-12.bundle"), new byte[]{7});
            Path stale = session(player, "Mk1kZ2"), busy = session(player, "ABC345");
            Path mixed = session(player, "AaBbCc"), linked = session(player, "a1b2c3");
            Path unknown = Files.createDirectory(player.resolve("aether-assets-ZZZZZZ"));
            Files.createFile(unknown.resolve("5-12.bundle"));
            Files.createFile(mixed.resolve("unrelated.dat"));
            Files.createFile(mixed.resolve("memory-not-owned"));
            Files.createSymbolicLink(linked.resolve("5-12.bundle"), original);
            Path alias = Files.createSymbolicLink(player.resolve("aether-assets-xyxyxy"), game);
            Files.createFile(game.resolve(".aether-session"));
            try (FileChannel global = FileChannel.open(cache.resolve("player.lock"),
                         StandardOpenOption.CREATE, StandardOpenOption.WRITE);
                 FileLock held = global.lock()) {
                GameImport.releaseOldAssets(home.toFile(), cache.toFile(), game.toFile(), saves.toFile(), held);
                check(Files.exists(stale));
                Files.createFile(player.resolve("source-index"));
                Files.createFile(player.resolve("data.apk"));
                GameImport.releaseOldAssets(home.toFile(), cache.toFile(), game.toFile(), saves.toFile(), null);
                GameImport.releaseOldAssets(game.toFile(), cache.toFile(), game.toFile(), saves.toFile(), held);
                GameImport.releaseOldAssets(home.toFile(), cache.toFile(), stale.toFile(), saves.toFile(), held);
                GameImport.releaseOldAssets(home.toFile(), cache.toFile(), game.toFile(), player.toFile(), held);
                check(Files.exists(stale));
                try (FileChannel owner = FileChannel.open(busy.resolve(".aether-session"), StandardOpenOption.WRITE);
                     FileLock live = owner.lock()) {
                    GameImport.releaseOldAssets(home.toFile(), cache.toFile(), game.toFile(), saves.toFile(), held);
                    check(!Files.exists(stale) && Files.exists(busy));
                }
                GameImport.releaseOldAssets(home.toFile(), cache.toFile(), game.toFile(), saves.toFile(), held);
                check(!Files.exists(busy));
            }
            check(Files.isSymbolicLink(alias) && Files.isSymbolicLink(linked.resolve("5-12.bundle")));
            check(Files.exists(unknown.resolve("5-12.bundle")) && Files.exists(mixed.resolve("5-12.bundle.mobile-0")));
            check(Files.exists(mixed.resolve("unrelated.dat")) && Files.readAllBytes(original)[0] == 7);
            check(Files.exists(player.resolve("source-index")) && Files.exists(player.resolve("data.apk")));
        } finally {
            GameImport.remove(root.toFile());
        }
    }

    public static void main(String[] args) throws Exception {
        UnityViewport wide = UnityViewport.fit(2400, 1080, 16.0 / 9);
        check(wide.width == 1920 && wide.height == 1080);
        UnityViewport tablet = UnityViewport.fit(1024, 768, 16.0 / 9);
        check(tablet.width == 1024 && tablet.height == 576);
        UnityViewport portrait = UnityViewport.fit(1080, 2400, 9.0 / 16);
        check(portrait.width == 1080 && portrait.height == 1920);
        UnityViewport classic = UnityViewport.fit(1920, 1080, 4.0 / 3);
        check(classic.width == 1440 && classic.height == 1080);
        check(UnityViewport.fit(960, 540, Double.NaN).width == 960);
        check(UnityViewport.fit(0, 640, 1.0).height == 0);
        verifyReleasedAssets();
        verify(false, true);
        verify(false, false);
        verify(true, true);
        verify(true, false);
    }
}
