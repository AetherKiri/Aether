"""Per-game native Ren'Py host, using Aether-owned sessions and save folders.

The embedded loop and allowlisted JSON probe share the same interpreter.
The command-line entry point also supports isolated SDK diagnostics.
"""
import argparse
import ast
import ctypes
import hashlib
import io
import json
import importlib.util
import os
from pathlib import Path
import pickle
import re
import shutil
import stat
import sys
import threading
import traceback
import types


_manifest = {}


def copy_file(source, destination):
    """Use APFS copy-on-write where available; never link writable game files."""
    cloned = False
    if sys.platform == "darwin":
        library = ctypes.CDLL(None, use_errno=True)
        clone = library.clonefile
        clone.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_int]
        clone.restype = ctypes.c_int
        cloned = clone(os.fsencode(source), os.fsencode(destination), 0) == 0
    if not cloned:
        if "embedded" in sys.modules and _manifest.get("embedded"):
            import embedded
            with source.open("rb") as src, destination.open("wb") as dst:
                while chunk := src.read(1024 * 1024):
                    dst.write(chunk)
                    embedded.checkpoint()
            shutil.copystat(source, destination)
        else:
            shutil.copy2(source, destination)
    destination.chmod(stat.S_IMODE(source.stat().st_mode) | stat.S_IWUSR)


def mirror_game(source, destination):
    """Stage a writable game tree; keep saves and engine caches separate."""
    source = source.resolve(strict=True)
    destination.mkdir(parents=True, exist_ok=False)
    for root, directories, files in os.walk(source, followlinks=False):
        root = Path(root)
        excluded = {"__pycache__", ".git"} | ({"saves", "savedata", "cache"} if root == source else set())
        directories[:] = [name for name in directories if name not in excluded]
        for name in directories:
            if (root / name).is_symlink():
                raise ValueError(f"Symlinked game directories are not supported: {root / name}")
            (destination / (root / name).relative_to(source)).mkdir()
        for name in files:
            path = root / name
            resolved = path.resolve(strict=True)
            if not resolved.is_relative_to(source) or not resolved.is_file():
                raise ValueError(f"Game resource escapes its directory: {path}")
            copy_file(resolved, destination / path.relative_to(source))


def patch_directories(root):
    """Read the translation launcher's declared paths without executing it."""
    root = root.resolve(strict=True)
    environment = root / "environment.txt"
    if not environment.is_file():
        return []
    value = ""
    for statement in ast.parse(environment.read_text(encoding="utf-8-sig"), str(environment)).body:
        if not isinstance(statement, ast.Assign) or not any(
                isinstance(target, ast.Name) and target.id == "LCHH_RENPY_PATCH_SEARCHPATH"
                for target in statement.targets):
            continue
        value = ast.literal_eval(statement.value)
        if not isinstance(value, str):
            raise ValueError("LCHH_RENPY_PATCH_SEARCHPATH must be a literal string")
    result = []
    for name in value.split("::"):
        if not name.strip():
            continue
        path = (root / name.strip().replace("\\", "/")).resolve(strict=True)
        if not path.is_relative_to(root) or path == root:
            raise ValueError(f"Translation patch escapes its game directory: {name}")
        if not path.is_dir():
            raise ValueError(f"Translation patch is not a directory: {name}")
        if path not in result:
            result.append(path)
    return result


def stage_patches(root, project, cache):
    result = []
    for index, source in enumerate(patch_directories(root)):
        destination = project / "patches" / str(index)
        mirror_game(source, destination)
        identity = source.relative_to(root.resolve()).as_posix()
        compiled = cache / "patches" / hashlib.sha256(identity.encode("utf-8")).hexdigest()
        restore_compiled(destination, compiled)
        result.append((destination, compiled))
        print("[Aether] Translation patch:", identity)
    return result


def archive_priority(filename, patches):
    path = Path(filename).resolve()
    for index, patch in enumerate(patches):
        if path.is_relative_to(Path(patch).resolve()):
            return index
    return len(patches)


def load_archive_index(data):
    # Python 2 RPA indexes store inline binary resource headers as str. The
    # SDK's general-purpose unpickler decodes those as UTF-8, then its RPA3
    # reader encodes them as Latin-1. Keep binary fields as bytes and decode
    # only filenames, so both old byte strings and modern Unicode keys work.
    index = pickle.loads(data, encoding="bytes")
    return {name.decode("utf-8", "surrogateescape") if isinstance(name, bytes) else name: records
            for name, records in index.items()}


def split_inline_lengths(index):
    """Convert 8.6 split records from total resource size to on-disk size."""
    for records in index.values():
        if len(records) < 2:
            continue
        for i, record in enumerate(records[:-1]):
            if len(record) != 1 or not isinstance(record[0], bytes):
                continue
            body = records[i + 1]
            if len(body) == 2:
                offset, length = body
                if length < len(record[0]):
                    raise ValueError("RPA inline prefix exceeds resource length")
                records[i + 1] = (offset, length - len(record[0]))


def load_inline_archive(name):
    # The 8.5 SDK creates a split stream for inline prefixes but omits its
    # return, falling through to lower-priority archives. Use the same SDK
    # stream implementation for that case; leave all other entries to it.
    import renpy.loader
    for filename, index in renpy.loader.archives:
        if name not in index:
            continue
        records = index[name]
        if len(records) == 1 and len(records[0]) == 3 and records[0][2]:
            offset, length, prefix = records[0]
            stream = renpy.loader.RWopsIO
            header = stream.from_buffer(prefix, name=name)
            # RPA length includes the inline bytes, which are not on disk.
            body = stream(filename, "rb", base=offset, length=length - len(prefix))
            return io.BufferedReader(stream.from_split(header, body, name=name))
        return None
    return None


def restore_compiled(game, cache):
    if not cache.exists():
        return
    for compiled in cache.rglob("*.rpyc"):
        target = game / compiled.relative_to(cache)
        if not target.exists() and target.with_suffix(".rpy").is_file():
            copy_file(compiled, target)


def persist_compiled(game, cache):
    for compiled in game.rglob("*.rpyc"):
        if compiled.name == "_aether_host_overlay.rpyc" or not compiled.with_suffix(".rpy").is_file():
            continue
        target = cache / compiled.relative_to(game)
        target.parent.mkdir(parents=True, exist_ok=True)
        temporary = target.with_suffix(".tmp")
        copy_file(compiled, temporary)
        os.replace(temporary, target)


RPA_RA_HEADER = b"RPA-R.A "


def normalize_rpa_ra_index(infile, index, data_end):
    """Resolve the remaining XOR mask in a marker-delimited RPA-R.A index."""
    marker = b"Made with Ren'Py."
    header_size = 34
    first = header_size + len(marker)
    if not first <= data_end < infile.seek(0, os.SEEK_END):
        raise ValueError("Invalid RPA-R.A data section")
    infile.seek(header_size)
    if infile.read(len(marker)) != marker:
        raise ValueError("Missing RPA-R.A marker")

    # The SDK has applied the header key. Each file has a single contiguous
    # payload, preceded by the same marker, with no inline bytes or gaps.
    lengths = {}
    for records in index.values():
        if len(records) != 1 or len(records[0]) not in (2, 3) or any(records[0][2:]):
            raise ValueError("Unsupported RPA-R.A record")
        offset, length = records[0][:2]
        if type(offset) is not int or type(length) is not int or min(offset, length) < 0 or offset in lengths:
            raise ValueError("Invalid RPA-R.A offset or length")
        lengths[offset] = length

    # Index order is arbitrary. Each possible first offset determines a mask.
    # Follow consecutive record boundaries to the exact start of the index.
    # Bound the total work even for malformed indexes with many partial fits.
    budget = 4 * len(lengths)
    mask = None
    for offset in lengths:
        candidate = offset ^ first
        position = header_size
        for _ in range(len(lengths)):
            budget -= 1
            if budget < 0:
                raise ValueError("Too many candidate RPA-R.A layouts")
            position += len(marker)
            size = lengths.get(position ^ candidate)
            if size is None:
                break
            position += size ^ candidate
            if position > data_end:
                break
        else:
            if position == data_end:
                if mask is not None:
                    raise ValueError("Ambiguous RPA-R.A layout")
                mask = candidate
    if mask is None:
        raise ValueError("Invalid RPA-R.A layout")
    return {name: [(offset ^ mask, length ^ mask, *prefix) for offset, length, *prefix in records]
            for name, records in index.items()}


def normalize_rpa3_index(infile, index):
    """Handle RPA-R.A and reversed RPA-3.0 records without changing the archive.

    Both RPA-3.0 orders can be in bounds, so require every sampled resource
    signature at the swapped offsets and none at the standard offsets.
    Ambiguous RPA-3.0 archives keep the SDK's interpretation.
    """
    signatures = {
        ".rpyc": ((0, b"RENPY RPC2"),), ".rpymc": ((0, b"RENPY RPC2"),),
        ".png": ((0, b"\x89PNG\r\n\x1a\n"),),
        ".jpg": ((0, b"\xff\xd8\xff"),), ".jpeg": ((0, b"\xff\xd8\xff"),),
        ".webp": ((0, b"RIFF"), (8, b"WEBP")),
        ".ogg": ((0, b"OggS\x00"),), ".opus": ((0, b"OggS\x00"),),
        ".wav": ((0, b"RIFF"), (8, b"WAVE")),
        ".flac": ((0, b"fLaC"),),
        ".ttf": ((0, b"\x00\x01\x00\x00"),), ".otf": ((0, b"OTTO"),),
        ".ttc": ((0, b"ttcf"),),
        ".webm": ((0, b"\x1aE\xdf\xa3"),), ".mkv": ((0, b"\x1aE\xdf\xa3"),),
        ".mp4": ((4, b"ftyp"),),
    }
    position = infile.tell()
    try:
        infile.seek(0)
        header = infile.read(34)
        if header.startswith(RPA_RA_HEADER):
            return normalize_rpa_ra_index(infile, index, int(header[8:24], 16))
        if not header.startswith(b"RPA-3.0 ") or not isinstance(index, dict):
            return index
        data_end = int(header[8:24], 16)
        if not 34 <= data_end <= infile.seek(0, os.SEEK_END):
            return index
        # A format choice applies to the entire archive, including unknown
        # resource types and continuation chunks, not just the sampled files.
        for records in index.values():
            if not isinstance(records, (list, tuple)) or not records:
                return index
            for record in records:
                if not isinstance(record, (list, tuple)) or len(record) not in (2, 3):
                    return index
                length, offset = record[:2]
                if type(offset) is not int or type(length) is not int:
                    return index
                if offset < 34 or length < 0 or offset + length > data_end:
                    return index

        matches = 0
        probes = 0
        for name, records in index.items():
            expected = signatures.get(Path(name).suffix.lower()) if isinstance(name, str) else None
            if expected is None:
                continue
            record = records[0]
            # An inline prefix is shared by both interpretations and cannot
            # establish which on-disk offset is correct.
            if len(record) == 3 and record[2]:
                continue
            size = max(offset + len(magic) for offset, magic in expected)

            def matches_at(offset, length):
                if offset < 34 or length < size or offset + length > data_end:
                    return False
                infile.seek(offset)
                data = infile.read(size)
                return all(data[start:start + len(magic)] == magic for start, magic in expected)

            if matches_at(record[0], record[1]):
                return index
            matches += matches_at(record[1], record[0])
            probes += 1
            if probes == 32:
                break
        if not matches or matches != probes:
            return index
        return {name: [(record[1], record[0], *record[2:]) for record in records]
                for name, records in index.items()}
    finally:
        infile.seek(position)


def engine_bindings():
    """Keep original callables by identity, before a game installs its hooks.

    The SDK backup pickles functions by module/name, so unpickling a replaced
    function resolves to the game's replacement. It also keeps classes by
    identity and cannot undo their patched methods on its own.
    """
    bindings = []
    seen = set()
    for name, module in list(sys.modules.items()):
        if not (name == "renpy" or name.startswith("renpy.")) or not isinstance(module, types.ModuleType):
            continue
        targets = [module] + [value for value in list(vars(module).values())
                              if isinstance(value, type) and value.__module__.startswith("renpy.")]
        for target in targets:
            if id(target) in seen:
                continue
            seen.add(id(target))
            for key, value in vars(target).copy().items():
                if callable(value) or isinstance(value, (staticmethod, classmethod, property)):
                    bindings.append((target, key, value))
    return bindings


def restore_engine_bindings(bindings):
    for target, key, value in bindings:
        if vars(target).get(key) is not value:
            setattr(target, key, value)


def unload_game_modules(game_root):
    """Reload game Python, including archive modules, in the next session."""
    import renpy
    importer = getattr(getattr(renpy, "importer", None), "RenpyImporter", ())
    root = str(Path(game_root).resolve()) + os.sep if game_root else ""
    for name, module in reversed(list(sys.modules.items())):
        if not isinstance(module, types.ModuleType) or name == "renpy" or name.startswith("renpy."):
            continue
        filename = str(vars(module).get("__file__") or "")
        if not (isinstance(vars(module).get("__loader__"), importer) or filename.startswith("$game/")
                or (root and filename.startswith(root))):
            continue
        sys.modules.pop(name, None)
        parent, _, child = name.rpartition(".")
        parent_module = sys.modules.get(parent)
        if parent_module is not None and vars(parent_module).get(child) is module:
            delattr(parent_module, child)


def run_engine(sdk, patches=()):
    import renpy

    # These are distributor hooks in the original launcher. Mobile launchers
    # choose a shared Documents/private directory before processing --savedir;
    # supply Aether's per-game namespace before any persistent data is read.
    spec = importlib.util.spec_from_file_location("_aether_renpy_entry", sdk / "renpy.py")
    entry = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = entry
    spec.loader.exec_module(entry)
    entry.path_to_saves = lambda *_args, **_kwargs: _manifest["saves"]
    if patches:
        original_searchpath = entry.predefined_searchpath
        entry.predefined_searchpath = lambda common: [str(path) for path in patches] + original_searchpath(common)
    previous_main = sys.modules.get("__main__")
    entry.__name__ = "__main__"
    sys.modules["__main__"] = entry
    original_import = renpy.import_all
    archive_handler = None
    original_reader = None
    original_index = None
    original_archive_loads = None
    archive_callbacks = None
    ra_handlers = None
    added_config = []
    bindings = []

    def import_with_archive_compat():
        nonlocal archive_handler, original_reader, original_index, original_archive_loads, archive_callbacks, bindings
        nonlocal ra_handlers
        # Keep the SDK's interpreter backup free of session-local closures.
        # Embedded reopen supplies its own one-shot import hook; call it too.
        renpy.import_all = original_import
        original_import()
        bindings = engine_bindings()
        if _manifest.get("embedded"):
            import embedded
            embedded.pace_startup(renpy)
        # Some ports declare preferences for a custom fixed-resolution FBO.
        # Accept these advisory settings with the upstream renderer, which
        # continues rendering at the native viewport size. Do not replace a
        # future SDK's own implementation or relax validation of other names.
        for name, default in (("fixed_resolution", None), ("fixed_resolution_filter", "linear")):
            if not hasattr(renpy.config, name):
                setattr(renpy.config, name, default)
                added_config.append(name)
        archive_handler = renpy.loader.RPAv3ArchiveHandler
        original_reader = archive_handler.read_index
        # RPA-R.A uses the same header widths and compressed index as RPA-3.0.
        # Reuse the SDK reader and only adjust its decoded records in memory.
        _, handlers = renpy.loader.archive_handlers.spec(".rpa")
        if not any(header == RPA_RA_HEADER for header, _ in handlers):
            handlers.append((RPA_RA_HEADER, archive_handler))
            ra_handlers = handlers
        original_archive_loads = renpy.loader.loads
        renpy.loader.loads = load_archive_index
        split_records = hasattr(renpy.loader, "IOSubFile")
        if not split_records:
            archive_callbacks = renpy.loader.file_open_callbacks
            archive_callbacks.insert(archive_callbacks.index(renpy.loader.load_from_archive), load_inline_archive)

        def read_index(infile):
            index = original_reader(infile)
            if split_records:
                split_inline_lengths(index)
            normalized = normalize_rpa3_index(infile, index)
            if normalized is not index:
                print("[Aether] Normalized RPA index:", getattr(infile, "name", "<archive>"))
            return normalized

        archive_handler.read_index = staticmethod(read_index)
        if patches:
            original_index = renpy.loader.index_archives

            def index_archives():
                original_index()
                # The SDK sorts RPA names in reverse order, independently of
                # searchpath. Keep that order within each directory, but put
                # declared patch archives ahead of the original game's RPAs.
                renpy.loader.archives.sort(key=lambda item: archive_priority(item[0], patches))

            renpy.loader.index_archives = index_archives

    renpy.import_all = import_with_archive_compat
    try:
        entry.main()
    finally:
        if renpy.import_all is import_with_archive_compat:
            renpy.import_all = original_import
        if ra_handlers is not None and (RPA_RA_HEADER, archive_handler) in ra_handlers:
            ra_handlers.remove((RPA_RA_HEADER, archive_handler))
        if archive_handler is not None:
            archive_handler.read_index = staticmethod(original_reader)
        if original_archive_loads is not None:
            renpy.loader.loads = original_archive_loads
        if archive_callbacks is not None and load_inline_archive in archive_callbacks:
            archive_callbacks.remove(load_inline_archive)
        if original_index is not None:
            renpy.loader.index_archives = original_index
        for name in added_config:
            vars(renpy.config).pop(name, None)
        restore_engine_bindings(bindings)
        unload_game_modules(getattr(renpy.config, "gamedir", None))
        sys.modules["__main__"] = previous_main


def main():
    global _manifest
    import aether_renpy_host as session
    session.persist_compiled = persist_compiled
    _publish = session._publish
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", type=Path, required=True)
    args = parser.parse_args()
    _session = args.manifest.resolve().parent
    os.chmod(_session, 0o700)
    _manifest = json.loads(args.manifest.read_text(encoding="utf-8"))
    session._manifest = _manifest
    session._session = str(_session)
    if not _manifest.get("embedded"):
        threading.Thread(target=session._watch_parent, daemon=True).start()
    sdk = Path(_manifest["sdk"]).resolve(strict=True)
    source = Path(_manifest["game"]).resolve(strict=True)
    game_root = Path(_manifest.get("root", source.parent)).resolve(strict=True)
    project = _session / "project"
    # The host reuses one per-game session directory. Recover a mirror left by
    # a killed process; persistent saves and compiled statement IDs live outside it.
    if project.is_symlink():
        project.unlink()
    elif project.exists():
        shutil.rmtree(project)
    _compiled_projects = []
    exit_code = 1
    failed = False
    previous_cwd = Path.cwd()
    previous_argv = sys.argv[:]
    with (_session / "runtime.log").open("w", encoding="utf-8", buffering=1) as log:
        if not _manifest.get("embedded"):
            os.dup2(log.fileno(), 1)
            os.dup2(log.fileno(), 2)
        session._log = log
        sys.stdout = sys.stderr = session.SessionLog()
        sys.path.insert(0, str(sdk))
        os.environ["RENPY_LOG_BASE"] = str(_session)
        os.environ.pop("RENPY_SEARCHPATH", None)
        os.environ["RENPY_PATH_TO_SAVES"] = str(Path(_manifest["saves"]) / "_engine")
        try:
            import renpy
            if renpy.version_tuple[0] != 8:
                raise ValueError("The Python 3 host requires a Ren'Py 8 SDK")
            _publish("starting")
            session.checkpoint("start")
            mirror_game(source, project / "game")
            session.checkpoint("mirror")
            cache = Path(_manifest["saves"]) / "_engine"
            cache.mkdir(parents=True, exist_ok=True)
            session.markers = session.GameMarkers(str(source), str(project / "game"), _manifest["saves"])
            restore_compiled(project / "game", cache / "compiled")
            patches = stage_patches(game_root, project, cache)
            session._compiled_projects = _compiled_projects = [(project / "game", cache / "compiled")] + patches
            overlay = Path(__file__).with_name("overlay.rpy")
            overlay_path = project / "game/_aether_host_overlay.rpy"
            if overlay_path.exists() or overlay_path.with_suffix(".rpyc").exists():
                raise ValueError("The game uses Aether's reserved host-overlay filename")
            shutil.copy2(overlay, overlay_path)
            font_path = project / "game/_aether_ui_font.otf"
            if font_path.exists():
                raise ValueError("The game uses Aether's reserved host-font filename")
            copy_file(Path(_manifest["ui_font"]), font_path)
            Path(_manifest["saves"]).mkdir(parents=True, exist_ok=True)
            sys.argv = [str(sdk / "renpy.py"), str(project), "run", "--savedir", _manifest["saves"]]
            os.chdir(project)
            session.checkpoint("bootstrap")
            run_engine(sdk, [path for path, _cache in patches])
            exit_code = 0
        except SystemExit as error:
            exit_code = int(error.code or 0)
            if exit_code:
                failed = True
                _publish("error", error=f"Ren'Py exited with status {exit_code}")
        except BaseException as error:
            failed = True
            traceback.print_exc()
            _publish("error", error=str(error))
        finally:
            try:
                if not failed:
                    session.markers.sync(True)
                    # Preserve statement identities across VMs, including
                    # scripts loaded after startup, outside the original game.
                    for game, cache in _compiled_projects:
                        if game.exists():
                            persist_compiled(game, cache)
                    _publish("exited", exit_code=exit_code, restart=session.restart_requested)
            except Exception as error:
                exit_code = 1
                traceback.print_exc()
                _publish("error", error=str(error))
            os.chdir(previous_cwd)
            sys.argv = previous_argv
            if project.exists():
                shutil.rmtree(project)
    sys.stdout, sys.stderr = sys.__stdout__, sys.__stderr__
    return exit_code


if __name__ == "__main__":
    spec = importlib.util.spec_from_file_location("aether_renpy_host", Path(__file__).with_name("session.py"))
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    raise SystemExit(main())
