"""Python 2.7 entry point. Never run the imported game's launcher or SDK."""
from __future__ import print_function
import ctypes
import imp
import io
import json
import os
from os.path import dirname, isdir, isfile, islink, join, realpath, relpath
import shutil
import stat
import sys
import traceback
import types

import aether_renpy_host as session


def mkdir(path):
    if islink(path):
        raise ValueError("Invalid Ren'Py data directory")
    if not isdir(path):
        os.makedirs(path, 0o700)


def copy(source, target):
    if sys.platform == "darwin":
        clone = ctypes.CDLL(None).clonefile
        if clone(source.encode("utf-8"), target.encode("utf-8"), 0) == 0:
            os.chmod(target, stat.S_IMODE(os.stat(source).st_mode) | stat.S_IWUSR)
            return
    with open(source, "rb") as src, open(target, "wb") as dst:
        import embedded
        for chunk in iter(lambda: src.read(1024 * 1024), b""):
            dst.write(chunk)
            embedded.checkpoint()


def mirror(source, target):
    os.mkdir(target)
    for directory, folders, files in os.walk(source):
        dest = join(target, relpath(directory, source))
        if directory == source:
            folders[:] = [item for item in folders if item not in ("cache", "saves", "savedata")]
        for item in folders:
            if islink(join(directory, item)):
                raise ValueError("Ren'Py cannot mirror a linked directory")
            os.mkdir(join(dest, item))
        for item in files:
            path = realpath(join(directory, item))
            if not isfile(path) or not path.startswith(source + os.sep):
                raise ValueError("Invalid game resource path")
            copy(path, join(dest, item))


def compiled(game, cache, restore=False):
    source = cache if restore else game
    for directory, folders, files in os.walk(source):
        folders[:] = [f for f in folders if not islink(join(directory, f))]
        for item in files:
            if not item.endswith(".rpyc") or item == "_aether_host_overlay.rpyc":
                continue
            relative = relpath(join(directory, item), source)
            script = join(game, relative)
            saved = join(cache, relative)
            if not isfile(script[:-1]) or islink(script) or islink(saved):
                continue
            if restore:
                if not isfile(script):
                    copy(saved, script)
            else:
                mkdir(dirname(saved))
                copy(script, saved + ".tmp")
                os.rename(saved + ".tmp", saved)


def launch(sdk, project, saves, major):
    import renpy
    if renpy.version_tuple[0] != major:
        raise ValueError("The selected Ren'Py SDK does not match the game session")
    if major == 6:
        # The 7.x native modules are built-ins, not loose .so files.
        renpy.update_path = lambda *args: None
        # Java and Objective-C class proxies belong to the native SDK.
        renpy.backup_blacklist.update(("renpy.audio.androidhw", "renpy.audio.ioshw"))
        import renpy.lexersupport
        sys.modules["renpy.parsersupport"] = renpy.lexersupport
    entry = imp.load_source("_aether_renpy_entry", join(sdk, "renpy.py"))
    entry.path_to_saves = lambda *args, **kwargs: saves
    original = renpy.import_all
    def imported():
        renpy.import_all = original
        original()
        if major == 6:
            import renpy6
            renpy6.install()
        import embedded
        embedded.pace_startup(renpy)
        session.checkpoint("imports")
    renpy.import_all = imported
    main = sys.modules["__main__"]
    sys.modules["__main__"] = entry
    sys.argv = [join(sdk, "renpy.py"), project, "run", "--savedir", saves]
    before = set(sys.modules)
    try:
        entry.main()
    finally:
        sys.modules["__main__"] = main
        if major == 6 and hasattr(renpy, "audio"):
            renpy.audio.audio.quit()
        if renpy.import_all is imported:
            renpy.import_all = original
        for name in set(sys.modules) - before:
            module = sys.modules.get(name)
            if not isinstance(module, types.ModuleType):
                continue
            filename = vars(module).get("__file__") or ""
            if filename.startswith(("$game/", project + os.sep)):
                del sys.modules[name]


def main():
    session._session = directory = dirname(sys.argv[-1])
    with io.open(sys.argv[-1], encoding="utf-8") as stream:
        session._manifest = args = json.load(stream)
    major = int(args["version"][0])
    sdk = args["sdk"]
    source = realpath(args["game"])
    root = realpath(args["root"])
    saves = args["saves"]
    cache = join(saves, "_engine", args["version"])
    project = join(cache, "project")
    game = join(project, "game")
    # Never clean up a workspace through a linked save or engine directory.
    if any(islink(path) for path in (saves, join(saves, "_engine"), cache, project, game)):
        session._publish("error", error="Invalid Ren'Py workspace")
        return
    previous = os.getcwd(), sys.argv, sys.stdout, sys.stderr, sys.path[:]
    session.persist_compiled = compiled
    with io.open(join(directory, "runtime.log"), "w", encoding="utf-8", buffering=1) as log:
        session._log = log
        sys.stdout = sys.stderr = session.SessionLog()
        try:
            os.environ["RENPY_LOG_BASE"] = directory
            os.environ["RENPY_PATH_TO_SAVES"] = cache.encode("utf-8")
            os.environ.pop("RENPY_SEARCHPATH", None)
            session._publish("starting")
            session.checkpoint("start")
            mkdir(project)
            if isdir(game):
                shutil.rmtree(game)
            mirror(source, game)
            # Some PC distributions keep mutable companion files beside
            # game/. Seed them once and keep edits/deletions across launches.
            marker = join(project, ".initialized")
            if not isfile(marker):
                characters = join(root, "characters")
                if isdir(characters) and not islink(characters) and not isdir(join(project, "characters")):
                    mirror(characters, join(project, "characters"))
                open(marker, "wb").close()
            session.markers = session.GameMarkers(source, game, saves)
            session.checkpoint("mirror")
            bank = join(cache, "compiled")
            compiled(game, bank, True)
            session._compiled_projects = [(game, bank)]
            for name, path in [("_aether_host_overlay.rpy", join(directory, "overlay.rpy")),
                               ("_aether_ui_font.otf", args["ui_font"])]:
                if os.path.exists(join(game, name)) or os.path.exists(join(game, name + "c")):
                    raise ValueError("Reserved Aether filename: " + name)
                copy(path, join(game, name))
            os.chdir(project)
            session.checkpoint("bootstrap")
            try:
                launch(sdk.encode("utf-8"), project.encode("utf-8"), saves.encode("utf-8"), major)
            except SystemExit as error:
                if error.code:
                    raise
            session.markers.sync(True)
            compiled(game, bank)
            session._publish("exited", exit_code=0, restart=session.restart_requested)
        except BaseException as error:
            log.write(traceback.format_exc().decode("utf-8", "replace"))
            message = "Ren'Py exited with status %s" % error.code if isinstance(error, SystemExit) else str(error)
            session._publish("error", error=message)
        finally:
            cwd, sys.argv, sys.stdout, sys.stderr, sys.path[:] = previous
            os.chdir(cwd)
            if isdir(game) and not islink(game) and not islink(project):
                shutil.rmtree(game)
