package org.aether.unity;

import android.content.res.AssetManager;
import java.io.*;
import java.nio.channels.FileChannel;
import java.nio.channels.FileLock;
import java.nio.channels.OverlappingFileLockException;
import java.nio.charset.StandardCharsets;
import java.nio.file.*;
import java.security.MessageDigest;
import java.util.*;
import java.util.zip.*;

/** Prepare a per-game Unity import. Only complete generations are made visible to the player. */
final class GameImport {
    private static native boolean media(String path);
    static String[] mediaPlugins(File root) throws IOException {
        TreeSet<String> names = new TreeSet<>();
        if (root.isDirectory()) try (java.util.stream.Stream<Path> files = Files.walk(root.toPath())) {
            files.filter(Files::isRegularFile).forEach(path -> {
                String name = path.getFileName().toString();
                if (name.toLowerCase(Locale.ROOT).endsWith(".dll") && media(path.toString())) {
                    names.add(name); names.add(name.substring(0,name.length() - 4));
                }
            });
        }
        return names.toArray(new String[0]);
    }
    // Effekseer's P/Invoke structures depend on the exact plug-in version.
    // Match the same official x86 and x64 binaries as the Apple host.
    static boolean usesEffekseer160b(File plugins) throws IOException {
        if (!plugins.isDirectory()) return false;
        try (java.util.stream.Stream<Path> files = Files.walk(plugins.toPath())) {
            Iterator<Path> paths = files.filter(path -> path.getFileName().toString().equalsIgnoreCase("EffekseerUnity.dll")
                    && Files.isRegularFile(path)).iterator();
            while (paths.hasNext()) {
                MessageDigest digest;
                try { digest = MessageDigest.getInstance("SHA-256"); }
                catch (java.security.NoSuchAlgorithmException impossible) { throw new AssertionError(impossible); }
                try (InputStream in = new FileInputStream(paths.next().toFile())) {
                    byte[] buffer = new byte[BUFFER_SIZE];
                    for (int n; (n = in.read(buffer)) != -1;) digest.update(buffer, 0, n);
                }
                String hash = String.format(Locale.ROOT, "%064x", new java.math.BigInteger(1, digest.digest()));
                if (hash.equals("54efa0af01bfc394d4c607576c02464e89b6ba15efa17cd6b440ac91b21f017b") ||
                    hash.equals("9b901f6024a613fe1fab9f350b0150642de4f7fda046ec8224739714010320d4")) return true;
            }
        }
        return false;
    }
    static native String unpack(String archive, String destination);
    static native String convert(String data, String revision, boolean astc);
    static native String versionResource(String source, String destination);
    private static final int BUFFER_SIZE = 128 * 1024;

    static void check(String error) throws IOException { if (error != null) throw new IOException(error); }
    static void mkdir(File dir) throws IOException {
        if (!dir.isDirectory() && !dir.mkdirs()) throw new IOException("Cannot create " + dir);
    }
    static File privateDirectory(File parent, String name) throws IOException {
        if (name.isEmpty() || name.equals(".") || name.equals("..") || name.contains("/"))
            throw new IOException("Invalid Unity cache directory");
        File dir = new File(parent, name);
        if (!dir.mkdir() && !Files.isDirectory(dir.toPath(), LinkOption.NOFOLLOW_LINKS))
            throw new IOException("Cannot create private Unity directory " + name);
        return dir.getCanonicalFile();
    }
    static File[] list(File dir) throws IOException {
        File[] files = dir.listFiles();
        if (files == null) throw new IOException("Cannot read " + dir);
        Arrays.sort(files, Comparator.comparing(File::getName));
        return files;
    }
    static void remove(File path) throws IOException {
        if (path.isDirectory() && !Files.isSymbolicLink(path.toPath())) for (File file : list(path)) remove(file);
        Files.deleteIfExists(path.toPath());
    }
    // The IL2CPP process can be killed without executing native destructors.
    // Reclaim only private, marked sessions whose owner has released its lock.
    static void releaseOldAssets(File appData, File cache, File source, File saves, FileLock player) {
        if (player == null || !player.isValid() || player.isShared()) return;
        try {
            Path home = appData.getCanonicalFile().toPath();
            Path base = cache.getCanonicalFile().toPath();
            Path game = source.getCanonicalFile().toPath(), save = saves.getCanonicalFile().toPath();
            Path root = base.resolve("Player");
            if (!base.startsWith(home) || base.equals(home) || Files.isSymbolicLink(cache.toPath()) ||
                    base.startsWith(game) || game.startsWith(base) || base.startsWith(save) || save.startsWith(base) ||
                    !Files.isDirectory(root, LinkOption.NOFOLLOW_LINKS) ||
                    !Files.isRegularFile(root.resolve("source-index"), LinkOption.NOFOLLOW_LINKS) ||
                    !Files.isRegularFile(root.resolve("data.apk"), LinkOption.NOFOLLOW_LINKS)) return;
            for (File entry : list(root.toFile())) {
                if (!entry.getName().matches("aether-assets-[a-zA-Z0-9]{6}") ||
                        !Files.isDirectory(entry.toPath(), LinkOption.NOFOLLOW_LINKS)) continue;
                Path marker = entry.toPath().resolve(".aether-session");
                if (!Files.isRegularFile(marker, LinkOption.NOFOLLOW_LINKS)) continue;
                try (FileChannel channel = FileChannel.open(marker, StandardOpenOption.WRITE, LinkOption.NOFOLLOW_LINKS);
                     FileLock lease = channel.tryLock()) {
                    if (lease == null || channel.size() != 0) continue;
                    File[] assets = list(entry);
                    boolean known = true;
                    for (File asset : assets) {
                        if (asset.toPath().equals(marker)) continue;
                        if (!Files.isRegularFile(asset.toPath(), LinkOption.NOFOLLOW_LINKS) ||
                                !asset.getName().matches("[0-9]+-[0-9]+[.]bundle([.]mobile-[0-9]+([.]part)?)?|memory-[a-zA-Z0-9]{6}|capture-[0-9]+[.]png|[.]aether-copy-[0-9]+-[0-9]+")) {
                            known = false;
                            break;
                        }
                    }
                    if (!known) continue;
                    for (File asset : assets) if (!asset.toPath().equals(marker)) Files.delete(asset.toPath());
                    Files.delete(marker);
                    Files.delete(entry.toPath());
                } catch (OverlappingFileLockException | IOException busy) {
                    // A busy or inaccessible session can be retried on the next launch.
                }
            }
        } catch (IOException | UnsupportedOperationException unavailable) {
            // Cleanup is optional on filesystems without no-follow locks.
        }
    }
    static void move(File from, File to) throws IOException {
        Files.move(from.toPath(), to.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING);
    }
    static void copy(InputStream in, OutputStream out) throws IOException {
        byte[] buffer = new byte[BUFFER_SIZE];
        for (int n; (n = in.read(buffer)) != -1;) out.write(buffer, 0, n);
    }
    static String assetText(AssetManager assets, String path) throws IOException {
        try (InputStream in = assets.open(path); ByteArrayOutputStream out = new ByteArrayOutputStream()) {
            copy(in, out); return out.toString("UTF-8").trim();
        }
    }
    static void extractAsset(AssetManager assets, String path, File target, boolean readOnly) throws IOException {
        mkdir(target.getParentFile());
        try (InputStream in = assets.open(path); OutputStream out = new FileOutputStream(target)) {
            // Android 14 requires dynamically loaded DEX to be read-only before writing through this descriptor.
            if (readOnly && !target.setReadOnly()) throw new IOException("Cannot protect the bundled player classes");
            copy(in, out);
        }
    }
    private static boolean containsAscii(File file, byte[] needle) throws IOException {
        byte[] data = Files.readAllBytes(file.toPath());
        outer:
        for (int i = 0; i <= data.length - needle.length; ++i) {
            for (int j = 0; j < needle.length; ++j) if (data[i + j] != needle[j]) continue outer;
            return true;
        }
        return false;
    }
    private static boolean preserveDesktopMovieModule(String version, String entryName, File target) throws IOException {
        if (version == null || !(version.startsWith("2017.") || version.startsWith("2018."))) return false;
        if (!("Managed/UnityEngine.AudioModule.dll".equals(entryName) ||
              "Managed/UnityEngine.UnityWebRequestAudioModule.dll".equals(entryName) ||
              "Managed/UnityEngine.UnityWebRequestWWWModule.dll".equals(entryName))) return false;
        return target.isFile() && containsAscii(target, "MovieTexture".getBytes(java.nio.charset.StandardCharsets.US_ASCII));
    }
    static void expand(AssetManager assets, String archive, File parent) throws IOException {
        expand(assets, archive, parent, null);
    }
    static void expand(AssetManager assets, String archive, File parent, String version) throws IOException {
        expand(assets, archive, parent, version, false);
    }
    private static void expand(AssetManager assets, String archive, File parent, String version, boolean il2cpp) throws IOException {
        mkdir(parent);
        try (ZipInputStream in = new ZipInputStream(new BufferedInputStream(assets.open(archive)))) {
            for (ZipEntry entry; (entry = in.getNextEntry()) != null;) {
                if (il2cpp && entry.getName().startsWith("Managed/")) continue;
                File file = new File(parent, entry.getName());
                if (!file.getCanonicalPath().startsWith(parent.getCanonicalPath() + File.separator))
                    throw new IOException("Invalid engine pack member");
                if (entry.isDirectory()) { mkdir(file); continue; }
                if (preserveDesktopMovieModule(version, entry.getName(), file)) continue;
                mkdir(file.getParentFile());
                try (OutputStream out = new BufferedOutputStream(new FileOutputStream(file))) { copy(in, out); }
            }
        }
    }
    // Empty, read-only entries preserve directory enumeration for Mono. The
    // scripting adapter opens the original through a read-only descriptor.
    static boolean streamed(File root, File file, boolean split) {
        if (!file.toPath().startsWith(new File(root, "StreamingAssets").toPath())) return false;
        String name = file.getName();
        if (name.endsWith(".bin"))
            return file.length() >= (1L << 20) && new File(file.getParentFile(),
                name.substring(0, name.length() - 4) + ".idx").isFile();
        return name.endsWith(".asset") || (name.endsWith(".bundle") && !split);
    }

    private static void index(File root, File dir, DataOutputStream stamp, boolean game, boolean il2cpp, boolean split) throws IOException {
        for (File child : list(dir)) {
            if (Files.isSymbolicLink(child.toPath())) throw new IOException("Symbolic link in game import: " + child.getName());
            if (child.isDirectory()) {
                // WindowsServices resolves local assets from the original
                // tree and fingerprints each requested bundle separately.
                if (il2cpp && game && root.equals(dir) && child.getName().equals("StreamingAssets")) continue;
                index(root, child, stamp, game, il2cpp, split);
            }
            else if (child.isFile()) {
                stamp.writeUTF(root.toPath().relativize(child.toPath()).toString());
                if (game && !il2cpp && streamed(root, child, split)) {
                    stamp.writeLong(-1); stamp.writeLong(0);
                } else {
                    stamp.writeLong(child.length()); stamp.writeLong(child.lastModified());
                }
            }
        }
    }
    // A read-only external volume can retain large media archives in place. Loose
    // scene data and UnityFS bundles always go through the writable converter.
    private static boolean externalMedia(File root, File input) throws IOException {
        if (input.length() < 1024 * 1024 || input.canWrite() || sceneFile(root, input) ||
            input.toPath().startsWith(new File(root, "Managed").toPath()) ||
            input.toPath().startsWith(new File(root, "Plugins").toPath())) return false;
        try {
            if ((android.system.Os.statvfs(input.getPath()).f_flag & android.system.OsConstants.ST_RDONLY) == 0) return false;
        } catch (android.system.ErrnoException e) { throw new IOException(e); }
        byte[] magic = new byte[8];
        try (DataInputStream stream = new DataInputStream(new FileInputStream(input))) { stream.readFully(magic); }
        return !Arrays.equals(magic, new byte[]{'U', 'n', 'i', 't', 'y', 'F', 'S', 0});
    }
    private static void tree(File root, File source, File output, boolean game) throws IOException {
        tree(root, source, output, game, false, false, false);
    }
    private static void tree(File root, File source, File output, boolean game, boolean loose, boolean streaming, boolean il2cpp) throws IOException {
        mkdir(output);
        for (File file : list(source)) {
            String name = file.getName();
            if (game && source.equals(root) && (name.equals("data.unity3d") || name.equals("Mono") || name.equals("MonoBleedingEdge"))) continue;
            if (Files.isSymbolicLink(file.toPath())) throw new IOException("Unexpected symbolic link in import");
            File target = new File(output, name);
            if (file.isDirectory()) {
                if (il2cpp && source.equals(root) && name.equals("StreamingAssets")) continue;
                tree(root, file, target, game, loose, streaming, il2cpp);
            }
            else if (file.isFile() && !target.isFile()) {
                // Direct references are allowed only while preparing the private
                // stage. The importer replaces deferred bundles with regular
                // files and zip() consumes loose scene streams before publish.
                boolean apkStream = loose && source.equals(root) && sceneStream(name);
                boolean deferred = streaming && name.endsWith(".bundle") && file.length() >= (128L << 20) &&
                    file.toPath().startsWith(new File(root, "StreamingAssets/aa").toPath());
                if (game && !il2cpp && streamed(root, file, streaming)) {
                    if (!target.createNewFile() || !target.setReadOnly())
                        throw new IOException("Could not prepare a read-only streaming entry");
                } else if (apkStream || deferred || (game && externalMedia(root, file)))
                    Files.createSymbolicLink(target.toPath(), file.getAbsoluteFile().toPath());
                else try (InputStream in = new FileInputStream(file);
                          OutputStream out = new FileOutputStream(target)) {
                    copy(in, out);
                }
            }
        }
    }
    private static boolean sceneStream(String name) {
        return name.endsWith(".resS") || name.endsWith(".resource");
    }
    private static boolean sceneFile(File data, File file) {
        String name = file.getName();
        return file.getParentFile().equals(new File(data, "Resources")) ||
            (file.getParentFile().equals(data) && (name.equals("boot.config") || name.equals("globalgamemanagers") ||
            // Unity reads the assembly list and startup callbacks through the mounted APK.
            name.equals("ScriptingAssemblies.json") || name.equals("RuntimeInitializeOnLoads.json") ||
            name.equals("unity default resources") || name.equals("mainData") || name.matches("level[0-9]+") ||
            name.endsWith(".assets") || sceneStream(name)));
    }
    private static final class CountedStream extends FilterOutputStream {
        long position;
        CountedStream(OutputStream sink) { super(sink); }
        @Override public void write(int value) throws IOException { out.write(value); position++; }
        @Override public void write(byte[] bytes, int off, int len) throws IOException {
            out.write(bytes, off, len);
            position += len;
        }
    }

    private static void storeAsset(File file, String relative, ZipOutputStream out,
                                   CountedStream sink, byte[] buffer) throws IOException {
        CRC32 crc = new CRC32();
        try (InputStream in = new FileInputStream(file)) { for (int n; (n = in.read(buffer)) != -1;) crc.update(buffer, 0, n); }
        ZipEntry entry = new ZipEntry("assets/bin/Data/" + relative);
        entry.setMethod(ZipEntry.STORED); entry.setSize(file.length()); entry.setCompressedSize(file.length()); entry.setCrc(crc.getValue());
        // Match zipalign for the native AssetManager's memory-mapped, uncompressed data.
        entry.setTime(946684800000L);
        int nameLength = entry.getName().getBytes(java.nio.charset.StandardCharsets.UTF_8).length;
        int pad = (int) (-(sink.position + 30 + nameLength) & 3);
        if (pad != 0) {
            byte[] extra = new byte[4 + pad];
            extra[0] = 0x35; extra[1] = (byte) 0xd9; extra[2] = (byte) pad;
            entry.setExtra(extra);
        }
        out.putNextEntry(entry);
        try (InputStream in = new FileInputStream(file)) { copy(in, out); }
        out.closeEntry();
    }

    // Android's APK assets require 32-bit ZIP offsets. Keep startup files
    // together and move whole scene streams into additional resource APKs
    // before the main archive would need a ZIP64 central directory.
    static void splitStreams(File data, File root, long limit) throws IOException {
        List<File> streams = new ArrayList<>();
        long size = 0;
        for (File file : list(data)) {
            if (!file.isFile() || !sceneFile(data, file)) continue;
            size += file.length();
            if (sceneStream(file.getName())) streams.add(file);
        }
        streams.sort(Comparator.comparingLong(File::length).reversed());
        int part = 0;
        for (File file : streams) {
            if (size <= limit) break;
            if (file.length() >= 0xffff0000L)
                throw new IOException("A Unity resource stream is too large for an Android asset archive");
            File apk = new File(root, "stream-" + part++ + ".apk");
            try (CountedStream sink = new CountedStream(new BufferedOutputStream(new FileOutputStream(apk)));
                 ZipOutputStream out = new ZipOutputStream(sink)) {
                storeAsset(file, file.getName(), out, sink, new byte[BUFFER_SIZE]);
            }
            size -= file.length();
            Files.delete(file.toPath());
        }
        if (size > limit) throw new IOException("Unity scene data exceeds the Android APK offset limit");
    }

    static void writeDataApk(File data, File target, boolean il2cpp, byte[] id) throws IOException {
        splitStreams(data, target.getParentFile(), (4L << 30) - (128L << 20));
        try (CountedStream sink = new CountedStream(new BufferedOutputStream(new FileOutputStream(target)));
             ZipOutputStream out = new ZipOutputStream(sink)) {
            zip(data, data, out, sink, il2cpp);
            // Both backends use Unity's Android IL2CPP player. It checks this
            // token before extracting resources for a different game or build.
            String guid = UUID.nameUUIDFromBytes(id).toString().replace("-", "");
            out.putNextEntry(new ZipEntry("assets/bin/Data/unity_app_guid"));
            out.write(guid.getBytes(StandardCharsets.US_ASCII));
            out.closeEntry();
        }
    }

    private static void zip(File data, File dir, ZipOutputStream out, CountedStream sink,
                            boolean il2cpp) throws IOException {
        byte[] buffer = new byte[BUFFER_SIZE];
        for (File file : list(dir)) {
            String relative = data.toPath().relativize(file.toPath()).toString();
            if (file.isDirectory()) {
                if ((dir.equals(data) && (file.getName().equals("Resources") || file.getName().equals("Managed"))) ||
                    (il2cpp && (relative.equals("il2cpp_data") || relative.equals("il2cpp_data/Metadata") ||
                               relative.equals("il2cpp_data/Resources"))))
                    zip(data, file, out, sink, il2cpp);
                continue;
            }
            String name = file.getName();
            boolean runtimeFile = il2cpp && (relative.equals("il2cpp_data/Metadata/global-metadata.dat") ||
                (relative.startsWith("il2cpp_data/Resources/") && name.endsWith(".dat")));
            if (!runtimeFile && !sceneFile(data, file) && !(dir.getName().equals("Managed") &&
                (name.startsWith("UnityEngine") && name.endsWith(".dll") || name.equals("mscorlib.dll")))) continue;
            // Android looks for native scripting metadata below Managed,
            // while Windows keeps it in il2cpp_data beside the scenes.
            if (runtimeFile) relative = "Managed/" + relative.substring("il2cpp_data/".length());
            storeAsset(file, relative, out, sink, buffer);
            // Loose scene streams start as private staging links. The ASTC
            // converter can replace the link with a regular file. Both are
            // consumed by the mounted APK, and deletion never follows a link.
            // Android reads scenes from the mounted archive. Mono still
            // probes the managers header to select its native handle ABI.
            if (runtimeFile || (sceneFile(data, file) && (il2cpp || !name.equals("globalgamemanagers"))))
                Files.delete(file.toPath());
        }
    }
    private static List<File> desktopSidecars(File data) {
        File parent = data.getParentFile();
        if (parent == null) return Collections.emptyList();
        File archive = new File(parent, "CatSystem");
        if (!new File(data, "Managed/CatSystem.File.dll").isFile() || !archive.isDirectory()) return Collections.emptyList();
        List<File> result = new ArrayList<>();
        result.add(archive);
        String name = data.getName();
        if (name.toLowerCase(Locale.ROOT).endsWith("_data")) {
            String exe = name.substring(0, name.length() - 5) + ".exe";
            File[] siblings = parent.listFiles();
            if (siblings != null) {
                for (File entry : siblings) {
                    if (entry.isFile() && entry.getName().equalsIgnoreCase(exe)) {
                        result.add(entry);
                        break;
                    }
                }
            }
        }
        return result;
    }
    static void prepareCatSystemConfig(File config, File data) throws IOException {
        File destination = config;
        File appInfo = new File(data, "app.info");
        if (appInfo.isFile()) {
            String metadata = new String(Files.readAllBytes(appInfo.toPath()), StandardCharsets.UTF_8);
            String[] lines = metadata.split("\n", -1);
            if (lines.length >= 2) {
                for (int i = 0; i < 2; ++i) {
                    String name = lines[i].replace("\r", "");
                    if (name.isEmpty() || ".".equals(name) || "..".equals(name) || hasInvalidPathChars(name)) {
                        destination = config;
                        break;
                    }
                    destination = new File(destination, name);
                }
            }
        }
        mkdir(destination);
    }
    private static boolean hasInvalidPathChars(String value) {
        for (int i = 0; i < value.length(); ++i) {
            char c = value.charAt(i);
            if (c < 0x20 || c == 0x7f || c == '/' || c == '\\' || c == ':') return true;
        }
        return false;
    }
    // A cache eviction can remove individual members, including an empty
    // streaming entry. Record only the published files, not future saves or
    // temporary session files. The digest covers the entire inventory.
    static void seal(File root, byte[] id) throws Exception {
        MessageDigest sha = MessageDigest.getInstance("SHA-256");
        sha.update(id);
        File inventory = new File(root, "inventory");
        try (DataOutputStream out = new DataOutputStream(new BufferedOutputStream(
                new java.security.DigestOutputStream(new FileOutputStream(inventory), sha)));
             java.util.stream.Stream<Path> paths = Files.walk(root.toPath())) {
            Iterator<Path> it = paths.iterator();
            while (it.hasNext()) {
                Path path = it.next();
                if (path.equals(root.toPath()) || path.equals(inventory.toPath())) continue;
                out.writeUTF(root.toPath().relativize(path).toString());
                if (Files.isSymbolicLink(path)) {
                    out.writeLong(-2); out.writeUTF(Files.readSymbolicLink(path).toString());
                } else out.writeLong(Files.isDirectory(path) ? -1 : Files.size(path));
            }
            out.writeUTF("");
        }
        Files.write(new File(root, "source-index").toPath(), sha.digest());
    }

    static boolean complete(File root, byte[] id) throws Exception {
        Path base = root.toPath(), inventory = base.resolve("inventory"), index = base.resolve("source-index");
        if (!Files.isDirectory(base, LinkOption.NOFOLLOW_LINKS) ||
            !Files.isRegularFile(index, LinkOption.NOFOLLOW_LINKS) ||
            !Files.isRegularFile(inventory, LinkOption.NOFOLLOW_LINKS)) return false;
        MessageDigest sha = MessageDigest.getInstance("SHA-256");
        sha.update(id);
        try (DataInputStream in = new DataInputStream(new BufferedInputStream(
                new java.security.DigestInputStream(new FileInputStream(inventory.toFile()), sha)))) {
            for (;;) {
                String name = in.readUTF();
                if (name.isEmpty()) break;
                Path file = base.resolve(name);
                if (!file.normalize().startsWith(base) || file.equals(base)) return false;
                long length = in.readLong();
                if (length == -2) {
                    if (!Files.readSymbolicLink(file).toString().equals(in.readUTF())) return false;
                } else {
                    java.nio.file.attribute.BasicFileAttributes attr = Files.readAttributes(file,
                        java.nio.file.attribute.BasicFileAttributes.class, LinkOption.NOFOLLOW_LINKS);
                    if (length == -1 ? !attr.isDirectory() : !attr.isRegularFile() || attr.size() != length) return false;
                }
            }
            return in.read() == -1 && Files.size(index) == 32 && Arrays.equals(sha.digest(), Files.readAllBytes(index));
        } catch (IOException | InvalidPathException missing) {
            return false;
        }
    }

    static File profile(AssetManager assets, File base) throws Exception {
        byte[] id = assetText(assets, "aether-unity/profile-id").getBytes(StandardCharsets.US_ASCII);
        File profile = new File(base, "profile");
        try (FileChannel channel = FileChannel.open(new File(base, "profile.lock").toPath(),
                StandardOpenOption.WRITE, StandardOpenOption.CREATE, LinkOption.NOFOLLOW_LINKS);
             FileLock held = channel.lock()) {
            if (!complete(profile, id)) {
                File temp = new File(base, "profile-next");
                remove(temp);
                expand(assets, "aether-unity/profile.zip", temp);
                seal(temp, id);
                remove(profile);
                move(temp, profile);
            }
        }
        return profile;
    }

    // The caller holds the per-game lock in the old directory. Only retire
    // recognized Unity generations after a complete replacement is available.
    static void retireLegacy(File files, File legacy, File source, File saves, FileLock lock) {
        if (lock == null || !lock.isValid() || lock.isShared()) return;
        try {
            Path games = files.getCanonicalFile().toPath().resolve("cache/games");
            Path base = legacy.getCanonicalFile().toPath();
            // Android may spell the same app home /data/data or /data/user/0.
            String key = legacy.getParentFile().getName();
            if (!key.matches(".+--[a-f0-9]{16}") || !legacy.getName().equals("unity") ||
                    !base.equals(games.resolve(key).resolve("unity")) ||
                    source.toPath().startsWith(base) || base.startsWith(source.toPath()) ||
                    saves.toPath().startsWith(base) || base.startsWith(saves.toPath())) return;
            for (String name : new String[]{"Player", "previous", "preparing"}) {
                Path dir = base.resolve(name);
                if (Files.isDirectory(dir, LinkOption.NOFOLLOW_LINKS) &&
                    Files.isRegularFile(dir.resolve("source-index"), LinkOption.NOFOLLOW_LINKS) &&
                    Files.isRegularFile(dir.resolve("data.apk"), LinkOption.NOFOLLOW_LINKS))
                    remove(dir.toFile());
            }
        } catch (IOException ignored) {
            // The in-app cache controls can still remove old entries.
        }
    }

    static void retireBundleVersions(File cache, File current) {
        // The player lock is held. Remove only this game's obsolete
        // converter generations and abandoned, unpublished files.
        try {
            for (File entry : list(cache)) {
                if (entry.equals(current) || !entry.getName().matches("bundles-[0-9a-f]{64}(-astc)?") ||
                    !Files.isDirectory(entry.toPath(), LinkOption.NOFOLLOW_LINKS)) continue;
                remove(entry);
            }
            for (File entry : list(current)) {
                if (entry.getName().endsWith(".part") && Files.isRegularFile(entry.toPath(), LinkOption.NOFOLLOW_LINKS))
                    Files.deleteIfExists(entry.toPath());
            }
        } catch (IOException ignored) {
            // A concurrent system eviction can remove an entry first.
        }
    }

    static File prepare(AssetManager assets, File source, String version, File cache, File saves, boolean il2cpp, boolean astc) throws Exception {
        String pack = "aether-unity/" + version;
        List<File> sidecars = desktopSidecars(source);
        boolean loose = new File(source, "globalgamemanagers").isFile() &&
            (il2cpp || version.startsWith("2020.") || version.startsWith("2021.") ||
             version.startsWith("2022.") || version.startsWith("6000."));
        boolean streaming = !il2cpp && loose && version.equals("2020.3.48f1") &&
            new File(source, "StreamingAssets/aa/catalog.json").isFile();
        MessageDigest sha = MessageDigest.getInstance("SHA-256");
        try (DataOutputStream stamp = new DataOutputStream(new java.security.DigestOutputStream(new OutputStream() {
            @Override public void write(int ignored) {}
            @Override public void write(byte[] ignored, int start, int length) {}
        }, sha))) {
            if (version.startsWith("6000.")) stamp.writeUTF("gles-requirements-1");
            stamp.writeBoolean(il2cpp);
            stamp.writeBoolean(astc);
            if (astc) stamp.writeUTF("mobile-textures-2");
            if (il2cpp) {
                File assembly = null;
                for (File file : list(source.getParentFile())) {
                    if (file.isFile() && file.getName().equalsIgnoreCase("GameAssembly.dll")) {
                        if (assembly != null) throw new IOException("Ambiguous GameAssembly.dll");
                        assembly = file;
                    }
                }
                if (assembly == null) throw new IOException("The game requires a separate GameAssembly.dll");
                stamp.writeLong(assembly.length());
                stamp.writeLong(assembly.lastModified());
            }
            stamp.writeUTF(assetText(assets, pack + "/pack-id")); stamp.writeUTF(source.getCanonicalPath()); index(source, source, stamp, true, il2cpp, streaming);
            for (File sidecar : sidecars) {
                if (sidecar.isDirectory()) index(sidecar.getParentFile(), sidecar, stamp, false, false, false);
                else if (sidecar.isFile()) {
                    stamp.writeUTF("../" + sidecar.getName());
                    stamp.writeLong(sidecar.length()); stamp.writeLong(sidecar.lastModified());
                }
            }
        }
        byte[] id = sha.digest();
        mkdir(cache); mkdir(saves);
        File active = new File(cache, "Player"), stage = new File(cache, "preparing"), old = new File(cache, "previous");
        remove(stage);
        if (!active.exists() && old.exists()) move(old, active);
        if (!complete(active, id) || !new File(active,"data.apk").isFile() ||
                !new File(active,"Game_Data").isDirectory()) {
            try {
                mkdir(stage);
                File data = new File(stage, "Game_Data");
                if (!new File(source, "globalgamemanagers").isFile()) check(unpack(new File(source,"data.unity3d").getPath(), data.getPath()));
                tree(source, source, data, true, loose, streaming, il2cpp);
                boolean textCore2019 = "2019.4.40f1".equals(version);
                File font = new File(data, textCore2019 ? "Managed/UnityEngine.TextCoreModule.dll"
                                                       : "Managed/UnityEngine.TextCoreFontEngineModule.dll");
                if (!il2cpp && (textCore2019 || "2021.3.45f1".equals(version)) && font.isFile())
                    Files.move(font.toPath(), new File(stage, "textcore-source").toPath());
                expand(assets, pack + "/data.zip", data, version, il2cpp);
                for (File sidecar : sidecars) {
                    File dest = new File(stage, sidecar.getName());
                    if (sidecar.getName().toLowerCase(Locale.ROOT).endsWith(".exe")) check(versionResource(sidecar.getPath(), dest.getPath()));
                    else if (sidecar.isDirectory()) tree(sidecar, sidecar, dest, true);
                }
                check(convert(data.getPath(), version, astc));
                if (streaming) {
                    try (java.util.stream.Stream<Path> files = Files.walk(new File(data, "StreamingAssets/aa").toPath())) {
                        if (files.anyMatch(path -> path.toString().endsWith(".bundle") && Files.isSymbolicLink(path)))
                            throw new IOException("Unresolved external Unity bundle");
                    }
                }
                writeDataApk(data, new File(stage, "data.apk"), il2cpp, id);
                seal(stage, id);
                remove(old);
                if (active.exists()) move(active, old);
                try { move(stage, active); }
                catch (IOException e) { if (old.exists() && !active.exists()) move(old, active); throw e; }
            } catch (Exception failure) {
                try { remove(stage); } catch (IOException cleanup) { failure.addSuppressed(cleanup); }
                throw failure;
            }
        }
        remove(old);
        File saveData = new File(saves,"SaveData"), seed = new File(saves,".unity-save-import");
        if (!saveData.isDirectory()) {
            remove(seed); mkdir(seed);
            File original = new File(source.getParentFile(), "SaveData");
            if (original.isDirectory()) tree(original, original, seed, false);
            move(seed, saveData);
        }
        File link = new File(active,"SaveData");
        if (!Files.isSymbolicLink(link.toPath()) || !Files.readSymbolicLink(link.toPath()).equals(saveData.toPath())) {
            File temporary = new File(active, ".save-link-" + java.util.UUID.randomUUID());
            Files.createSymbolicLink(temporary.toPath(), saveData.toPath());
            try {
                Files.move(temporary.toPath(), link.toPath(), java.nio.file.StandardCopyOption.ATOMIC_MOVE,
                        java.nio.file.StandardCopyOption.REPLACE_EXISTING);
            } finally {
                Files.deleteIfExists(temporary.toPath());
            }
        }
        return active;
    }
}
