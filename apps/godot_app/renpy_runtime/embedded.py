"""Cooperative native loop; all entry points stay on one Python owner thread."""

import os
import sys
import time
from greenlet import greenlet, getcurrent
if sys.version_info[0] == 2:
    import imp
    import pygame_sdl2 as pygame
else:
    import importlib.util
    import renpy.pygame as pygame

clock = getattr(time, "monotonic", time.time)

_root = getcurrent()
_runner = None
_deadline = 0.0
_poll = pygame.event.poll
_input = []


def input_events(events):
    _input.extend(events[:256])


def _drain_input():
    host = sys.modules.get("aether_renpy_host")
    if host is None or not host._ready:
        del _input[:]
        return
    events, _input[:] = _input[:], []
    for event in events:
        host.input_event(event)


def _yield():
    _root.switch()


def _poll_event():
    if clock() >= _deadline:
        _yield()
    _drain_input()
    return _poll()


def _wait_event(*args, **kwargs):
    while True:
        _drain_input()
        event = _poll()
        if event.type != pygame.NOEVENT:
            return event
        _yield()


pygame.event.poll = _poll_event
pygame.event.wait = _wait_event


def _load(name, path):
    if sys.version_info[0] == 2:
        # Python 2 clears module globals on collection. Refresh the existing
        # dictionary so SDK log references retain a live SessionLog.
        return imp.load_source(name, path)
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


def checkpoint():
    # Yield at SDK file/statement boundaries, never inside arbitrary C calls.
    if _runner is getcurrent() and clock() >= _deadline:
        _yield()


def pace_startup(renpy):
    session = sys.modules["aether_renpy_host"]

    def wrap(target, name):
        original = vars(target)[name]

        def run(*args, **kwargs):
            checkpoint()
            return original(*args, **kwargs)

        session.startup_hooks.append((target, name, original, run))
        setattr(target, name, run)

    wrap(renpy.script.Script, "load_appropriate_file")
    wrap(renpy.python, "py_compile")
    wrap(renpy.execution.Context, "run")


def open_session(manifest):
    global _runner
    del _input[:]
    if _runner is not None and not _runner.dead:
        raise RuntimeError("A Ren'Py game is already running")
    import renpy
    if _runner is not None and hasattr(renpy.backup, "objects_pickle"):
        # bootstrap's finally block already released the renderer on exit.
        state = getattr(renpy, "session", {})
        state["_keep_renderer"] = True
        renpy.display.draw = None
        try:
            renpy.reload_all()
        finally:
            state.pop("_keep_renderer", None)
        # import_all establishes the module backup once per interpreter.
        # Bootstrap calls it again; keep the restored baseline instead of
        # copying late-loaded third-party module objects into a new backup.
        original_import = renpy.import_all
        def imported():
            renpy.import_all = original_import
        renpy.import_all = imported
    directory = os.path.dirname(manifest)
    session = _load("aether_renpy_host", os.path.join(directory, "session.py"))
    path = os.path.join(directory, "host.py")
    host = _load("_aether_player", path)
    sys.argv = [path, "--manifest", manifest]
    def launch():
        try:
            return host.main()
        finally:
            session.finish_startup()

    _runner = greenlet(launch)


def step():
    global _deadline
    if _runner is not None and not _runner.dead:
        _deadline = clock() + 0.006
        _runner.switch()


def close_session():
    if _runner is not None and not _runner.dead:
        try:
            _runner.throw(SystemExit(0))
        except SystemExit:
            # A not-yet-started greenlet has not entered host.main's handler.
            # Never let SystemExit reach the embedding CPython entry point.
            pass
    if hasattr(pygame.display, "destroy"):
        pygame.display.destroy()
    else:
        pygame.display.quit()


def pause(value):
    import renpy
    if hasattr(renpy, "audio"):
        (renpy.audio.audio.pause_all if value else renpy.audio.audio.unpause_all)()
    host = sys.modules.get("aether_renpy_host")
    if host is not None and host._ready:
        host.release_keys()
        host.release_pointer()
