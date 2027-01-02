"""Build the two isolated Python 2 runtimes from official SDK inputs."""
import re
import shutil
import subprocess
import zipfile

from renpy_copy import clone

INPUTS = {
    "6.99.14.3": {
        "sdk.zip": "32920de7afbf1ce9373ff3628daefe9c68a4404971ae58ae523e6d888fc7de8c",
    },
    "7.8.7": {
        "sdk.zip": "51d5936c61d1d57626fa79f8b4839b0f4cc41c5e27f0632ae8e3fa6cbb0c5853",
        "sdkarm.tar.bz2": "cb42e32fecea6384fe7a6d1634d77da141acd8617ec4aff16ac4dc4a6f745339",
        "rapt.zip": "b212bba59594d976afaee4f30eb9ee2d0170bf030d240b0e165d8b422b722a3a",
        "renios.zip": "faaabec4ec65efa8803a5a7222f6e40183c5fe8354c1ee4eeb78e978826cee86",
    },
}


def sources(cache, fetch, extract, platform, arch):
    cache.mkdir(parents=True, exist_ok=True)
    def sdk(version, name):
        return fetch(cache, version + "-" + name,
                     f"https://www.renpy.org/dl/{version}/renpy-{version}-{name}", INPUTS[version][name])

    python = cache / "Python-2.7.18"
    if not python.exists():
        extract(fetch(cache, "python.tgz", "https://www.python.org/ftp/python/2.7.18/Python-2.7.18.tgz",
                      "da3080e3b488f648a3d7a4560ddee895284c3380b11d6de75edb986526b9a814"), cache)
    config = cache / "python-config"
    config.mkdir(exist_ok=True)
    if not (config / "pyconfig.h").is_file():
        # CPython 2 predates Apple Silicon. We only need the host ABI headers.
        script = (python / "configure").read_text().replace('case `/usr/bin/arch` in',
            'case `/usr/bin/arch` in\n        arm64) MACOSX_DEFAULT_ARCH="arm64" ;;')
        (config / "configure").write_text(script)
        with (config / "configure.log").open("w") as log:
            subprocess.run(["sh", "configure", "--srcdir=" + str(python), "--without-ensurepip"],
                           cwd=config, stdout=log, stderr=subprocess.STDOUT, check=True)
    greenlet = cache / "greenlet-1.1.3"
    if not greenlet.exists():
        extract(fetch(cache, "greenlet.tar.gz",
            "https://files.pythonhosted.org/packages/a0/d5/70772b3693f086a362f122516225a43fe4f1182e17158c81ba1ab271ab9b/greenlet-1.1.3.tar.gz",
            "bcb6c6dd1d6be6d38d6db283747d07fda089ff8c559a835236560a4410340455"), cache)
    native = "py2-mac-universal" if platform == "macos" else "py2-linux-" + ("aarch64" if arch == "arm64" else "x86_64")
    if platform == "linux" and arch == "arm64" and not (cache / "arm").exists():
        extract(sdk("7.8.7", "sdkarm.tar.bz2"), cache / "arm")
    for version in INPUTS:
        prefix = "renpy-" + version + "-sdk/"
        with zipfile.ZipFile(sdk(version, "sdk.zip")) as archive:
            for name in archive.namelist():
                if not name.startswith(prefix) or name.endswith("/"):
                    continue
                rel = name[len(prefix):]
                if rel.startswith("renpy/") and rel.endswith((".pyc", ".pyo")):
                    continue
                if not (rel in ("renpy.py", "LICENSE.txt") or rel.startswith(("renpy/", "lib/python2.7/", "lib/" + native + "/"))):
                    continue
                target = cache / version / rel
                if not target.exists():
                    target.parent.mkdir(parents=True, exist_ok=True)
                    target.write_bytes(archive.read(name))
    if platform == "linux" and arch == "arm64":
        shutil.copytree(next((cache / "arm").glob("*/lib/" + native)), cache / "7.8.7/lib" / native, dirs_exist_ok=True)
    mobile = "rapt.zip" if platform == "android" else "renios.zip" if platform.startswith("ios") else None
    return (python / "Include", config, greenlet, sdk("7.8.7", mobile) if mobile else None)


def adapt_six(engine, seven):
    # 6.99 predates ARM64 macOS and Android. Keep the original script engine,
    # common scripts and GUI, adapting its Python callers to the 7.8 C modules.
    for subdir in ("compat", "uguu"):
        shutil.copytree(seven / subdir, engine / subdir, copy_function=clone)
    for file in ("styledata/styleutil.py", "gl/glfunctions.py"):
        shutil.copyfile(seven / file, engine / file)
    def replace(file, old, new):
        path = engine / file
        source = path.read_text()
        if old not in source:
            raise ValueError("Unexpected 6.99 SDK in " + file)
        path.write_text(source.replace(old, new))
    # All hosts use a loose writable mirror, including Android. Upstream
    # 6.99 expects its launcher to have packed the entire game into the APK.
    replace("main.py", "    if renpy.android:\n        renpy.config.searchpath = [ ]\n        renpy.config.commondir = None", "")
    replace("audio/audio.py", "paused=self.synchro_start", "synchro_start=self.synchro_start")
    replace("audio/audio.py", "renpysound.unpause_all()", "renpysound.global_pause(False)")
    replace("audio/audio.py", "renpysound.fadeout(self.number, int(secs * 1000))", "renpysound.fadeout(self.number, secs)")
    replace("audio/audio.py", "QueueEntry(filename, int(fadein * 1000)", "QueueEntry(filename, fadein")
    replace("audio/audio.py", "return renpysound.get_pos(self.number)", "return int(renpysound.get_pos(self.number) * 1000)")
    replace("audio/audio.py", "renpysound.set_volume(self.number, vol)", "renpysound.set_volume(self.number, vol ** 2)")
    replace("audio/audio.py", '            periodic_thread.join()', '    if periodic_thread is not None:\n        periodic_thread.join()\n        periodic_thread = None')
    replace("__init__.py", '    renpy.display.draw.deinit()', '    if renpy.display.draw is not None:\n        renpy.display.draw.deinit()')
    replace("__init__.py", '        if mobile:\n            return\n\n        for m in sys.modules.values():', '        for m in sys.modules.values():')
    replace("__init__.py", '    if not mobile:\n        backup = Backup()', '    backup = Backup()')
    replace("__init__.py", '    if mobile:\n        raise Exception("Reloading is not supported on mobile platforms.")', '')
    replace("display/core.py", '"renpy.gl.gldraw", "GLDraw"', '"renpy6", "Draw"')
    replace("text/text.py", "for hyperlink, hx, hy, hw, hh in layout.hyperlinks:",
            "for hyperlink, hx, hy, hw, hh, valid_st in layout.hyperlinks:")
    replace("text/font.py", "FTFace(font_file, index)", "FTFace(font_file, index, fn)")
    replace("text/text.py", "textsupport.tweak_glyph_spacing", "textsupport.adjust_glyph_spacing")
    replace("text/text.py", "self.scale_int(style.line_leading))", "self.scale_int(style.line_leading), 0)")
    replace("text/text.py", "style.ruby_style.yoffset), sw, sh", "style.ruby_style.yoffset), 0, sw, sh")
    replace("display/layout.py", "Render(w, h, opaque=False)", "Render(w, h)")
    replace("display/transition.py", "Render(width, height, opaque=not self.alpha)", "Render(width, height)")
    # The old transform math was moved out of accelerator in 7.x. Keep the
    # original implementation, dropping only Cython's local type declarations.
    source = (engine / "display/accelerator.pyx").read_text()
    source = source[:source.index("from sdl2")] + source[source.index("IDENTITY = "):]
    source = re.sub(r"    cdef double (\w+) = ", r"    \1 = ", source)
    source = re.sub(r"    cdef .*\n", "", source).replace("<double>", "").replace("cimport", "import")
    (engine / "display/legacy_render.py").write_text(source)
    replace("display/transform.py", "import renpy.display.accelerator", "import renpy.display.accelerator\nimport renpy.display.legacy_render")
    replace("display/transform.py", "accelerator.transform_render", "legacy_render.transform_render")


def stage(cache, destination, greenlet):
    seven = cache / "7.8.7"
    for version in INPUTS:
        root = destination / "legacy" / version[0]
        for name in ("renpy", "lib/python2.7"):
            shutil.copytree((seven if name.startswith("lib/") else cache / version) / name, root / name, copy_function=clone)
        for name in ("renpy.py", "LICENSE.txt"):
            clone(cache / version / name, root / name)
        package = root / "lib/python2.7/site-packages/greenlet"
        package.mkdir(parents=True)
        clone(greenlet / "src/greenlet/__init__.py", package / "__init__.py")
        for name in ("LICENSE", "LICENSE.PSF"):
            clone(greenlet / name, package / name)
        if version.startswith("6"):
            adapt_six(root / "renpy", seven / "renpy")
            clone(seven / "LICENSE.txt", root / "LICENSE-native.txt")
        (root / "AETHER_NATIVE_SDK.txt").write_text(
            f"Ren'Py {version} adapted for Aether, native modules from 7.8.7, Python 2.7.18 and greenlet 1.1.3.\n"
            "https://www.renpy.org/ https://github.com/python-greenlet/greenlet\n")
        yield version[0], root


def desktop(cache, output, inputs, platform, arch):
    from stage_renpy_native import isolate_sdl
    include, config, greenlet, _ = inputs
    mac = platform == "macos"
    native = "py2-mac-universal" if mac else "py2-linux-" + ("aarch64" if arch == "arm64" else "x86_64")
    for major, root in stage(cache, output, greenlet):
        folder = root / "lib" / native
        folder.mkdir()
        # The Linux SDK has no DT_SONAME. Give greenlet a unique DT_NEEDED
        # for each Python 2 VM so it cannot bind to the first imported SDK.
        link_name = "renpython" if mac else "renpython" + major
        lib = folder / ("lib" + link_name + (".dylib" if mac else ".so"))
        original = "librenpython.dylib" if mac else "librenpython.so"
        clone(cache / "7.8.7/lib" / native / original, lib)
        flags = ["-shared", "-Wl,-rpath,$ORIGIN"]
        if mac:
            subprocess.run(["install_name_tool", "-id", "@loader_path/" + lib.name, lib], check=True)
            isolate_sdl(lib, "RP" + major)
            flags = ["-dynamiclib", "-arch", arch]
        subprocess.run(["cc", "-O2", "-fPIC", *flags, "-I" + str(include), "-I" + str(config),
                        greenlet / "src/greenlet/greenlet.c", "-L" + str(folder), "-l" + link_name,
                        "-o", folder / "_greenlet.so"], check=True)
