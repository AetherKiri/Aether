"""Session state and controls shared by the Python 2 and 3 players."""
from __future__ import division
import base64
from collections import deque
import io
import json
import math
import os
import re
import sys
import time

string_types = (basestring,) if sys.version_info[0] == 2 else (str,)
clock = getattr(time, "monotonic", time.time)
started = clock()
timings = {}
persist_compiled = None
markers = None
startup_hooks = []


def finish_startup():
    for target, name, original, hook in startup_hooks:
        if vars(target).get(name) is hook:
            setattr(target, name, original)
    del startup_hooks[:]


def atomic_json(path, value):
    temporary = os.path.splitext(str(path))[0] + ".tmp"
    with open(temporary, "wb") as stream:
        stream.write(json.dumps(value, ensure_ascii=False).encode("utf-8"))
    os.rename(temporary, str(path))


def checkpoint(name):
    timings[name] = round(clock() - started, 3)


_manifest = {}
_session = None
_ack = 0
_ready = False
_last_publish = 0.0
_inspect_names = []
_command_error = ""
_keys_down = set()
_raw_keys_down = set()
_mouse_position = (0, 0)
_mouse_buttons = [False, False, False]
_compiled_projects = []
_log = None
controls_visible = False
menu_visible = False
restart_requested = False
_controls_frame = {}
_controls_image = None
_controls_events = deque(maxlen=128)
_controls_sequence = 0
_controls_captured = False
_controls_hovered = False


class SessionLog(object):
    """Mobile Ren'Py snapshots its log sinks; keep the open file out of saves."""
    encoding = "utf-8"

    def write(self, value):
        log = sys.modules["aether_renpy_host"]._log
        if sys.version_info[0] == 2 and isinstance(value, str):
            value = value.decode("utf-8", "replace")
        return log.write(value) if log is not None and not log.closed else len(value)

    def flush(self):
        log = sys.modules["aether_renpy_host"]._log
        if log is not None and not log.closed:
            log.flush()

    def isatty(self):
        return False


def inspect_value(value, depth=0):
    if value is None or isinstance(value, (bool, int)):
        return value
    if isinstance(value, float):
        return value if not (math.isinf(value) or math.isnan(value)) else str(value)
    if isinstance(value, string_types):
        return value[:2048]
    if depth < 2:
        if isinstance(value, (list, tuple)):
            return [inspect_value(item, depth + 1) for item in value[:16]]
        if isinstance(value, dict):
            return {name: inspect_value(item, depth + 1) for name, item in list(value.items())[:16] if isinstance(name, string_types)}
    return {"type": type(value).__name__}


def _publish(phase="ready", **extra):
    renpy = sys.modules.get("renpy")

    value = {"phase": phase, "ack": _ack, "pid": os.getpid(),
             "version": getattr(renpy, "version_only", ""), "controls": controls_visible,
             "menu": menu_visible, "controls_events": list(_controls_events), "command_error": _command_error}
    if _ready and phase == "ready":
        value["renderer"] = dict(renpy.exports.get_renderer_info())
        value["size"] = list(renpy.exports.get_physical_size())
        rect = renpy.display.interface.old_text_rect
        if rect is not None:
            x, y, w, h = rect
            point = renpy.display.draw.untranslate_point(x, y + h)
            width, height = value["size"]
            value["ime"] = [point[0] / max(1, width), point[1] / max(1, height)]
        if _manifest.get("debug"):
            # Read the already substituted Text; never evaluate the game's
            # interpolation expressions a second time from the probe.
            value["audio"] = bool(renpy.audio.audio.pcm_ok)
            value["music_position"] = renpy.audio.music.get_pos()
            screen = renpy.exports.get_screen("say")
            what = screen.widgets.get("what") if screen is not None else None
            value["dialogue"] = "".join(part for part in (what.text or []) if isinstance(part, string_types)) if isinstance(what, renpy.text.text.Text) else ""
            value["main_menu"] = renpy.exports.get_screen("main_menu") is not None
            value["variables"] = {name: inspect_value(getattr(renpy.store, name, None)) for name in _inspect_names}
    value.update(extra)
    value["startup"] = dict(timings)
    atomic_json(os.path.join(_session, "state.json"), value)


def _pygame():
    import renpy
    return renpy.display.core.pygame


def key(name, pressed, modifier=None, repeat=False, text=None):
    pygame = _pygame()
    keys = {"esc": pygame.K_ESCAPE, "enter": pygame.K_RETURN, "space": pygame.K_SPACE,
            "ctrl": pygame.K_LCTRL, "up": pygame.K_UP, "down": pygame.K_DOWN,
            "left": pygame.K_LEFT, "right": pygame.K_RIGHT,
            "pgup": pygame.K_PAGEUP, "pgdn": pygame.K_PAGEDOWN,
            "f5": pygame.K_F5, "f9": pygame.K_F9}
    code = keys[name]
    if pressed:
        _keys_down.add(name)
    else:
        _keys_down.discard(name)
    if modifier is None:
        modifier = pygame.KMOD_CTRL if "ctrl" in _keys_down else 0
    pygame.event.post(pygame.event.Event(pygame.KEYDOWN if pressed else pygame.KEYUP,
        key=code, unicode=text if text is not None else "\r" if name == "enter" else " " if name == "space" else "", mod=modifier, repeat=repeat))


def tap_key(name):
    key(name, True)
    key(name, False)


def release_keys():
    for name in tuple(_keys_down):
        key(name, False)
    pygame = _pygame()
    for code in _raw_keys_down:
        pygame.event.post(pygame.event.Event(pygame.KEYUP, key=code, unicode="", mod=0, repeat=False))
    _raw_keys_down.clear()


def release_pointer():
    pygame = _pygame()
    for index, pressed in enumerate(_mouse_buttons):
        if pressed:
            pygame.event.post(pygame.event.Event(pygame.MOUSEBUTTONUP, button=index + 1, pos=_mouse_position))
    _mouse_buttons[:] = [False, False, False]


def input_event(event):
    """Translate Aether input at a safe point in the native SDL event loop."""
    global _mouse_position
    kind = event.get("type")
    if kind == "controls_frame":
        set_controls_frame(event)
        return
    pygame = _pygame()
    if kind == "composition":
        pygame.event.post(pygame.event.Event(pygame.TEXTEDITING, text=event.get("text", ""),
            start=int(event.get("start", 0)), length=int(event.get("length", 0))))
        return
    if kind == "key":
        name = event.get("key", "")
        text_input = event.get("text", "")
        def commit_text():
            # The original Python 2 Input consumes KEYDOWN.unicode directly.
            if sys.version_info[0] == 2 and name:
                return
            if event.get("pressed") and isinstance(text_input, string_types) and text_input and all(ord(c) >= 32 and ord(c) != 127 for c in text_input) and not int(event.get("mod", 0)) & (pygame.KMOD_CTRL | pygame.KMOD_ALT | pygame.KMOD_GUI):
                pygame.event.post(pygame.event.Event(pygame.TEXTINPUT, text=text_input))
        aliases = {"escape": "esc", "return": "enter", "pageup": "pgup", "pagedown": "pgdn", "control": "ctrl"}
        name = aliases.get(name, name)
        if name in {"esc", "enter", "space", "ctrl", "up", "down", "left", "right", "pgup", "pgdn", "f5", "f9"}:
            key(name, bool(event.get("pressed")), event.get("mod"), bool(event.get("repeat")), text_input)
            commit_text()
            return
        special = {"shift": "LSHIFT", "alt": "LALT", "meta": "LGUI", "backspace": "BACKSPACE", "tab": "TAB",
                   "delete": "DELETE", "insert": "INSERT", "home": "HOME", "end": "END"}
        symbol = special.get(name, name.upper() if re.match(r"^f(?:[1-9]|1[0-2])\Z", name) else name)
        code = getattr(pygame, "K_" + symbol, None)
        if code is None and len(name) == 1:
            code = ord(name)
        if code is not None:
            if event.get("pressed"):
                _raw_keys_down.add(code)
            else:
                _raw_keys_down.discard(code)
            pygame.event.post(pygame.event.Event(pygame.KEYDOWN if event.get("pressed") else pygame.KEYUP,
                key=code, unicode=event.get("text", ""), mod=int(event.get("mod", 0)), repeat=bool(event.get("repeat"))))
        commit_text()
        return
    if kind not in {"move", "button"}:
        return
    width, height = pygame.display.get_size()
    previous = _mouse_position
    _mouse_position = (int(float(event.get("x", 0)) * width), int(float(event.get("y", 0)) * height))
    pygame.event.post(pygame.event.Event(pygame.MOUSEMOTION, pos=_mouse_position,
        rel=(_mouse_position[0] - previous[0], _mouse_position[1] - previous[1]), buttons=tuple(_mouse_buttons), touch=bool(event.get("touch")), aether_input=True))
    if kind == "button":
        button = int(event.get("button", 1))
        pressed = bool(event.get("pressed"))
        if 1 <= button <= 3:
            _mouse_buttons[button - 1] = pressed
        if 1 <= button <= 7:
            pygame.event.post(pygame.event.Event(pygame.MOUSEBUTTONDOWN if pressed else pygame.MOUSEBUTTONUP,
                button=button, pos=_mouse_position, touch=bool(event.get("touch")), aether_input=True))


def set_controls_frame(frame):
    """Present the original Godot controls; the engine owns no menu widgets."""
    global _controls_frame, _controls_image, controls_visible, menu_visible
    import renpy
    _controls_frame = frame
    controls_visible = bool(frame.get("controls"))
    menu_visible = bool(frame.get("menu"))
    if frame.get("image"):
        _controls_image = renpy.display.im.Data(base64.b64decode(frame["image"]), "_aether_controls.png")
        renpy.exports.restart_interaction()
    _publish()


def controls_pointer(ev, x, y, width, height):
    """Return native pointer events to the shared Godot Control tree."""
    global _controls_captured, _controls_hovered, _controls_sequence
    pygame = _pygame()
    if getattr(ev, "aether_input", False) or ev.type not in (pygame.MOUSEMOTION, pygame.MOUSEBUTTONDOWN, pygame.MOUSEBUTTONUP):
        return False
    x, y = x / max(1, width), y / max(1, height)
    hit = any(rx <= x < rx + rw and ry <= y < ry + rh
              for rx, ry, rw, rh in _controls_frame.get("regions", []))
    routed = hit or _controls_captured
    if ev.type == pygame.MOUSEBUTTONDOWN and hit:
        _controls_captured = True
    if routed or (ev.type == pygame.MOUSEMOTION and _controls_hovered):
        _controls_sequence += 1
        event = {"seq": _controls_sequence, "x": x, "y": y,
                 "type": "move" if ev.type == pygame.MOUSEMOTION else "button"}
        if ev.type != pygame.MOUSEMOTION:
            event.update(button={2: 3, 3: 2}.get(ev.button, ev.button), pressed=ev.type == pygame.MOUSEBUTTONDOWN)
        _controls_events.append(event)
        _publish()
    _controls_hovered = hit
    if ev.type == pygame.MOUSEBUTTONUP:
        _controls_captured = False
    return routed


def restart_game():
    global restart_requested
    restart_requested = True
    quit_game()


def quit_game():
    import renpy
    release_keys()
    release_pointer()
    renpy.exports.quit(relaunch=False, status=0)


def _dispatch(command):
    global _inspect_names
    import renpy

    action = command.get("action", "")
    if action == "quit":
        quit_game()
    elif action == "key_tap":
        tap_key(command["key"])
    elif action == "key":
        key(command["key"], bool(command["pressed"]))
    elif action == "inspect" and _manifest.get("debug"):
        names = command.get("names", [])
        if not isinstance(names, list) or len(names) > 16 or any(not isinstance(name, string_types) or not re.match(r"^[A-Za-z_]\w*\Z", name) for name in names):
            raise ValueError("Invalid debug variable names")
        _inspect_names = names
    elif action == "screenshot" and _manifest.get("debug"):
        renpy.exports.screenshot(os.path.join(_session, "screenshot.png"))
    else:
        raise ValueError("Unsupported Ren'Py host command: %s" % action)


def _periodic():
    global _ack, _last_publish, _command_error
    if not _ready and not hasattr(sys.modules["renpy"].config, "display_start_callbacks"):
        _display_started()
    if not _manifest.get("embedded") and os.getppid() != int(_manifest["parent_pid"]):
        quit_game()
    path = os.path.join(_session, "command.json")
    if os.path.isfile(path):
        with io.open(path, encoding="utf-8") as stream:
            command = json.load(stream)
        sequence = int(command.get("seq", 0))
        if sequence > _ack:
            _ack = sequence
            _command_error = ""
            # Context changes from Quit/Load/Restart must reach Ren'Py's loop.
            try:
                _dispatch(command)
            except (KeyError, ValueError, TypeError) as error:
                _command_error = str(error)
    if markers is not None:
        markers.sync()
    now = clock()
    if _ready and now - _last_publish >= 0.1:
        _publish()
        _last_publish = now


def _display_started():
    global _ready
    for game, cache in _compiled_projects:
        persist_compiled(game, cache)
    finish_startup()
    checkpoint("display")
    _ready = True
    _publish()


def _watch_parent():
    while os.getppid() == int(_manifest["parent_pid"]):
        time.sleep(0.5)
    # The main-thread periodic callback normally performs the graceful quit.
    # Bound orphan lifetime even if a game blocks startup or its event loop.
    time.sleep(5)
    os._exit(0)


def install():
    import renpy
    # Some older scripts clear the launcher's --savedir during init. Restore
    # the per-game path before Ren'Py rebuilds its save locations.
    if renpy.config.savedir is None:
        renpy.config.savedir = _manifest["saves"]
    if _manifest.get("embedded") and _manifest.get("forward_input", True):
        pygame = _pygame()
        pygame.mouse.get_pos = lambda: _mouse_position
        pygame.mouse.get_pressed = lambda: tuple(_mouse_buttons)
    if _periodic not in renpy.config.periodic_callbacks:
        renpy.config.periodic_callbacks.append(_periodic)
    if not hasattr(renpy.config, "display_start_callbacks"):
        renpy.config.overlay_screens.append("_aether_renpy_overlay")
        return
    if _display_started not in renpy.config.display_start_callbacks:
        renpy.config.display_start_callbacks.append(_display_started)
    if "_aether_renpy_overlay" not in renpy.config.always_shown_screens:
        renpy.config.always_shown_screens.append("_aether_renpy_overlay")
    if _manifest.get("embedded"):
        renpy.config.quit_on_mobile_background = False




class GameMarkers(object):
    """Preserve small, extensionless state files written inside the game mirror.

    Keep a private override only while the installed copy is unchanged. A user
    removing or replacing the installed marker must be able to reset a game.
    """
    LIMIT = 65536

    def __init__(self, source, mirror, saves):
        self.folder = mirror
        self.path = os.path.join(saves, "_engine", "markers.json")
        self.original = {}
        self.changes = {}
        if os.path.isfile(self.path) and not os.path.islink(self.path):
            with io.open(self.path, encoding="utf-8") as f:
                previous = json.load(f)
            if not isinstance(previous, dict):
                raise ValueError("Invalid Ren'Py marker state")
        else:
            previous = {}
        for name in os.listdir(source):
            if "." in name or name.startswith("_"):
                continue
            path = os.path.join(source, name)
            if os.path.islink(path) or not os.path.isfile(path) or os.path.getsize(path) > self.LIMIT:
                continue
            stamp = [os.path.getmtime(path), self.read(path)]
            self.original[name] = stamp
            change = previous.get(name)
            if isinstance(change, dict) and change.get("source") == stamp:
                target = os.path.join(mirror, name)
                if change["value"] is None:
                    os.unlink(target)
                else:
                    with open(target, "wb") as f:
                        f.write(base64.b64decode(change["value"]))
                self.changes[name] = change
        if self.changes != previous:
            self.write()
        self.next_check = 0

    def read(self, path):
        with open(path, "rb") as f:
            return base64.b64encode(f.read(self.LIMIT)).decode("ascii")

    def sync(self, force=False):
        if not self.original or (not force and clock() < self.next_check):
            return
        self.next_check = clock() + 1
        changed = {}
        for name, stamp in self.original.items():
            path = os.path.join(self.folder, name)
            if os.path.islink(path):
                continue
            value = None
            if os.path.isfile(path):
                if os.path.getsize(path) > self.LIMIT:
                    continue
                value = self.read(path)
            if value != stamp[1]:
                changed[name] = {"source": stamp, "value": value}
        if changed != self.changes:
            self.changes = changed
            self.write()

    def write(self):
        import tempfile
        fd, name = tempfile.mkstemp(dir=os.path.dirname(self.path))
        with os.fdopen(fd, "wb") as stream:
            stream.write(json.dumps(self.changes).encode("utf-8"))
        os.rename(name, self.path)
