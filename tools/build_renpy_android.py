#!/usr/bin/env python3
"""Prepare a native Ren'Py Android runtime, private SDL Java host and JNI bridge."""
import argparse
import hashlib
from pathlib import Path
import re
import shutil
import subprocess
import zipfile

from renpy_copy import clone
import renpy_legacy

REPO = Path(__file__).resolve().parents[1]


def build_legacy(archive, major, root, output, jni, abi, compiler, cache, greenlet):
    # Each interpreter has a distinct SDL surface, native owner thread and JNI
    # class. The generated Activity chain forwards the Android lifecycle once.
    package = "org.aether.s" + major + "l"
    parent = "org.godotengine.godot.GodotActivity" if major == "6" else "org.aether.s6l.SDLActivity"
    prefix = "rapt/prototype/renpyandroid/src/main/java/org/libsdl/app/"
    library = "renpython" + major
    host = "aether_renpy_android" + major
    for name in archive.namelist():
        if not name.startswith(prefix) or not name.endswith(".java"):
            continue
        source = archive.read(name).decode().replace("org.libsdl.app", package)
        source = source.replace("nativeSetupJNI", "nativeSetupJN" + major)
        source = source.replace("openURL(", "openUR" + major + "(").replace("showToast(", "showToas" + major + "(")
        for method in ("getMotionListener", "getMainSharedObject", "getMainFunction", "loadLibraries",
                       "getLibraries", "pauseNativeThread", "resumeNativeThread"):
            source = source.replace(method + "(", method + major + "(")
        if name.endswith("/SDLActivity.java"):
            source = source.replace("extends Activity", "extends " + parent)
            source = re.sub(r"protected void (onCreate|onPause|onResume|onStart|onStop|onDestroy)\(", r"public void \1(", source)
            source = source.replace("super.onCreate(savedInstanceState);", """super.onCreate(savedInstanceState);
        if (!mBrokenLibraries && mSurface != null && mLayout != null) {
            mSingleton = this;
            SDL.setContext(this);
            return;
        }""")
            source = source.replace("public void onDestroy() {", "public void onDestroy() { if (isChangingConfigurations()) { super.onDestroy(); return; }")
            source = source.replace("mSDLThread.join();", "mSDLThread.join(1500);")
            source = source.replace("        setWindowStyle(false);", "")
            source = source.replace("        getWindow().getDecorView().setOnSystemUiVisibilityChangeListener(this);", "")
            source = source.replace("public static void setWindowStyle(boolean fullscreen) {",
                "public static void setWindowStyle(boolean fullscreen) { if (mSingleton instanceof org.renpy.android.PythonSDLActivity) return;")
            source = source.replace("new RelativeLayout(this)", "new RelativeLayout(getApplication())")
            source = source.replace("setContentView(mLayout);", """mSurface.setZOrderMediaOverlay(true);
        nativeSetenv("ANDROID_APK", getApplicationInfo().sourceDir);""")
            hook = f"protected void pauseNativeThread{major}()"
            source = source.replace(hook, f"""public View getRenpyContent{major}() {{ return mLayout; }}
    public void pauseRenpy{major}(boolean paused) {{
        if (paused) pauseNativeThread{major}(); else resumeNativeThread{major}();
    }}
    {hook}""")
            source = re.sub(r'protected String getMainSharedObject' + major + r'\(\) \{.*?\n    \}',
                f'protected String getMainSharedObject{major}() {{ return "lib{host}.so"; }}', source, flags=re.S)
            source = source.replace('return "SDL_main";', 'return "aether_renpy_android_main";')
            source = re.sub(r'protected String\[\] getLibraries' + major + r'\(\) \{.*?\n    \}',
                f'protected String[] getLibraries{major}() {{ return new String[]{{"{library}", "{host}"}}; }}', source, flags=re.S)
        target = output / "java" / package.replace(".", "/") / Path(name).name
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(source)
    binary = archive.read(f"rapt/prototype/renpyandroid/src/main/jniLibs/{abi}/librenpython.so")
    binary = binary.replace(b"org/libsdl/app/", (package.replace(".", "/") + "/").encode())
    binary = binary.replace(b"nativeSetupJNI", ("nativeSetupJN" + major).encode())
    binary = binary.replace(b"openURL\0", ("openUR" + major).encode() + b"\0")
    binary = binary.replace(b"showToast\0", ("showToas" + major).encode() + b"\0")
    (jni / ("lib" + library + ".so")).write_bytes(binary)
    if major == "7":
        bootstrap = root / "renpy/bootstrap.py"
        boundary = "        if renpy.android:\n            from jnius import autoclass"
        content = bootstrap.read_text()
        if content.count(boundary) != 1:
            raise RuntimeError("Unexpected Python 2 Android shutdown boundary")
        bootstrap.write_text(content.replace(boundary, '        if renpy.android and not os.environ.get("AETHER_RENPY_EMBEDDED"):\n            from jnius import autoclass'))
    for file in root.rglob("*"):
        if file.suffix in {".py", ".pyo", ".rpy"}:
            data = file.read_bytes()
            moved = data.replace(b"org.libsdl.app.", (package + ".").encode()).replace(b"org/libsdl/app/", (package.replace(".", "/") + "/").encode())
            if moved != data:
                file.write_bytes(moved)
    base = [str(compiler), "-O2", "-fPIC", "-I" + str(cache / "Python-2.7.18/Include"), "-I" + str(output)]
    obj = output / "greenlet2.o"
    subprocess.run(base + ["-x", "c", "-c", greenlet / "src/greenlet/greenlet.c", "-o", obj], check=True)
    exports = ["Java_org_aether_renpy_RenpyHost_native" + n for n in ("Open", "Close", "Input", "Error", "Shutdown")]
    subprocess.run(base + ["-D" + n + "=" + n + major for n in exports] + [
        "-std=c++17", "-Wno-register", "-shared", "-static-libstdc++", "-Wl,-z,defs", "-Wl,-z,max-page-size=16384",
        "-Wl,-soname,lib" + host + ".so", REPO / "bridge/renpy_runtime/android/native_host.cpp", obj,
        "-L" + str(jni), "-l" + library, "-llog", "-ldl", "-landroid", "-o", jni / ("lib" + host + ".so")], check=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sdk", type=Path, required=True)
    parser.add_argument("--rapt", type=Path, required=True)
    parser.add_argument("--greenlet-source", type=Path, required=True)
    parser.add_argument("--python-include", type=Path, required=True)
    parser.add_argument("--python-config", type=Path, required=True)
    parser.add_argument("--ndk", type=Path, required=True)
    parser.add_argument("--abi", choices=("arm64-v8a", "x86_64"), default="arm64-v8a")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--legacy-cache", type=Path, required=True)
    parser.add_argument("--legacy-rapt", type=Path, required=True)
    args = parser.parse_args()
    sdk, output = args.sdk.resolve(), args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    if "8.6.2.26112614" not in (sdk / "renpy/vc_version.py").read_text():
        parser.error("Use the matching Ren'Py 8.6.2 SDK")
    runtime = output / "runtime"
    for name in ("renpy", "lib/python3.12"):
        shutil.copytree(sdk / name, runtime / name, copy_function=clone, dirs_exist_ok=True,
                        ignore=shutil.ignore_patterns("__pycache__"))
    for name in ("renpy.py", "LICENSE.txt"):
        shutil.copy2(sdk / name, runtime / name)
    greenlet = args.greenlet_source.resolve()
    shutil.copytree(greenlet / "src/greenlet", runtime / "lib/python3.12/site-packages/greenlet",
                    copy_function=clone, dirs_exist_ok=True,
                    ignore=shutil.ignore_patterns("tests", "__pycache__", "*.cpp", "*.c", "*.h", "*.hpp", "platform"))
    license_dir = runtime / "licenses/greenlet"
    license_dir.mkdir(parents=True, exist_ok=True)
    for name in ("LICENSE", "LICENSE.PSF"):
        shutil.copy2(greenlet / name, license_dir / name)
    # Keep SDL's Java classes private. The official binary binds its own
    # symbols (DT_SYMBOLIC) and JNI_OnLoad registers methods by these class
    # strings, so equal-length renaming needs no ELF symbol/hash rewriting.
    java_root = output / "java"
    jni = output / "jni" / args.abi
    jni.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(args.rapt) as archive:
        prefix = "rapt/prototype/renpyandroid/src/main/java/org/libsdl/app/"
        for name in archive.namelist():
            if name.startswith(prefix) and name.endswith(".java"):
                content = archive.read(name).decode().replace("org.libsdl.app", "org.aether.sdl")
                if name.endswith("/SDLActivity.java"):
                    content = content.replace("extends Activity", "extends org.aether.s7l.SDLActivity")
                    content = re.sub(r"protected void (onCreate|onPause|onResume|onStart|onStop|onDestroy)\(", r"public void \1(", content)
                    content = content.replace("mSDLThread.join();", "mSDLThread.join(1500);")
                    content = content.replace("        setWindowStyle(false);", "        // Aether owns the Activity's window style.")
                    content = content.replace("        getWindow().getDecorView().setOnSystemUiVisibilityChangeListener(this);", "")
                    content = content.replace("        super.onCreate(savedInstanceState);", """        super.onCreate(savedInstanceState);
        if (!mBrokenLibraries && mSurface != null && mLayout != null) {
            // Keep the Python owner thread and native Surface across an
            // Activity configuration recreation, just like Godot's fragment.
            mSingleton = this;
            SDL.setContext(this);
            return;
        }""")
                    boundary = "    public void onDestroy() {"
                    if content.count(boundary) != 1:
                        raise RuntimeError("The SDK Activity destruction boundary changed")
                    content = content.replace(boundary, boundary + "\n        if (isChangingConfigurations()) { super.onDestroy(); return; }")
                    content = content.replace("new RelativeLayout(this)", "new RelativeLayout(getApplication())")
                    content = content.replace("public static void setWindowStyle(boolean fullscreen) {",
                        "public static void setWindowStyle(boolean fullscreen) {\n        if (mSingleton instanceof org.renpy.android.PythonSDLActivity) return; // Aether owns the top-level window.")
                target = java_root / "org/aether/sdl" / Path(name).name
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_text(content)
        for name in ("RenPySound.java", "VideoPlayer.java", "Action.java", "GenericBroadcastReceiver.java", "GenericBroadcastReceiverCallback.java", "ResourceManager.java"):
            target = java_root / "org/renpy/android" / name
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(archive.read("rapt/prototype/renpyandroid/src/main/java/org/renpy/android/" + name))
        library = archive.read(f"rapt/prototype/renpyandroid/src/main/jniLibs/{args.abi}/librenpython.so")
        library = library.replace(b"org/libsdl/app/", b"org/aether/sdl/")
        (jni / "librenpython.so").write_bytes(library)
    for file in (REPO / "bridge/renpy_runtime/android/src/main/java").rglob("*.java"):
        target = java_root / file.relative_to(REPO / "bridge/renpy_runtime/android/src/main/java")
        target.parent.mkdir(parents=True, exist_ok=True); shutil.copy2(file, target)
    bootstrap = runtime / "renpy/bootstrap.py"
    content = bootstrap.read_text()
    old = "        if renpy.android:\n            from jnius import autoclass"
    if content.count(old) != 1:
        raise RuntimeError("The SDK's Android shutdown boundary changed")
    bootstrap.write_text(content.replace(old, "        if renpy.android and not os.environ.get(\"AETHER_RENPY_EMBEDDED\"):\n            from jnius import autoclass"))
    for file in runtime.rglob("*"):
        if file.is_file() and file.suffix in {".py", ".pyc", ".rpy"}:
            data = file.read_bytes()
            changed = data.replace(b"org.libsdl.app.", b"org.aether.sdl.").replace(b"org/libsdl/app/", b"org/aether/sdl/")
            if data != changed: file.write_bytes(changed)
    (runtime / "AETHER_NATIVE_SDK.txt").write_text(
        "Ren'Py 8.6.2.26112614, CPython 3.12.8, greenlet 3.5.6. Native Android embedding.\n"
        "SDL JNI class names isolated to org.aether.sdl; bootstrap returns to Aether.\n"
        "Sources: https://github.com/renpy/renpy https://github.com/renpy/renpy-build https://github.com/python-greenlet/greenlet\n"
        "Rebuild with tools/build_renpy_android.py and bridge/renpy_runtime/android.\n")
    target = "aarch64-linux-android26" if args.abi == "arm64-v8a" else "x86_64-linux-android26"
    compiler = next((path / "bin" / (target + "-clang++")
                     for path in (args.ndk / "toolchains/llvm/prebuilt").iterdir()
                     if (path / "bin" / (target + "-clang++")).is_file()), None)
    if compiler is None:
        parser.error("The NDK has no host compiler for " + target)
    base = [str(compiler), "-std=c++17", "-O2", "-fPIC", "-I" + str(args.python_include.resolve()), "-I" + str(args.python_config.resolve())]
    objects = []
    for name, source in {"host":REPO / "bridge/renpy_runtime/android/native_host.cpp", "greenlet":greenlet / "src/greenlet/greenlet.cpp"}.items():
        obj = output / (name + "-" + args.abi + ".o")
        subprocess.run(base + ["-c", str(source), "-o", str(obj)], check=True)
        objects.append(str(obj))
    subprocess.run(base + ["-shared", "-static-libstdc++", "-Wl,-z,defs", "-Wl,-z,max-page-size=16384",
        "-Wl,-soname,libaether_renpy_android.so", *objects, "-L" + str(jni), "-lrenpython", "-llog", "-ldl", "-landroid",
        "-o", str(jni / "libaether_renpy_android.so")], check=True)
    cache = args.legacy_cache.resolve()
    greenlet2 = cache / "greenlet-1.1.3"
    # Linux configure can detect crypt.h, which the Android NDK does not ship.
    # Override only the Android copy shared by greenlet and the Python 2 host.
    config = (cache / "python-config/pyconfig.h").read_bytes()
    (output / "pyconfig.h").write_bytes(config + b"\n#undef HAVE_CRYPT_H\n")
    with zipfile.ZipFile(args.legacy_rapt) as archive:
        for major, root in renpy_legacy.stage(cache, runtime, greenlet2):
            build_legacy(archive, major, root, output, jni, args.abi, compiler, cache, greenlet2)
    assets = output / "assets"; assets.mkdir(exist_ok=True)
    with zipfile.ZipFile(assets / "aether_renpy_runtime.zip", "w", compression=zipfile.ZIP_DEFLATED) as archive:
        for file in sorted(runtime.rglob("*")):
            if file.is_file():
                info = zipfile.ZipInfo(file.relative_to(runtime).as_posix())
                info.compress_type = zipfile.ZIP_DEFLATED
                info.external_attr = 0o644 << 16
                archive.writestr(info, file.read_bytes())
    digest = hashlib.file_digest((assets / "aether_renpy_runtime.zip").open("rb"), "sha256").hexdigest()
    (assets / "aether_renpy_runtime.sha256").write_text(digest + "\n")
    print(output)


if __name__ == "__main__":
    main()
