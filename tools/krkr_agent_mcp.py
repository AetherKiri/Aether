#!/usr/bin/env python3
# /// script
# requires-python = ">=3.10"
# dependencies = ["mcp>=1.12,<2"]
# ///
"""Local stdio MCP server wrapping the standalone KiriKiri Agent host (krkr-agent-host).

Exposes deterministic startup, frame capture, input, accessibility, modal interception,
TJS REPL/watch, memory diagnostics, stderr log inspection, and loopback DAP debugging.
No game assets are exposed outside tool results returned to the local MCP client.
"""

from __future__ import annotations

import argparse
from collections import deque
import json
import os
from pathlib import Path
import queue
import socket
import subprocess
import sys
import tempfile
import threading
import time
from typing import Any, Literal, Optional


DEFAULT_EXECUTABLE_REL = Path("out/krkr-agent/tools/krkr-agent-host")
DEFAULT_BUILD_HINT = (
    "Build krkr-agent-host with:\n"
    "  cmake -S . -B out/krkr-agent -G Ninja "
    "-DCMAKE_BUILD_TYPE=Debug -DMACOS=ON -DCMAKE_OSX_ARCHITECTURES=arm64 "
    "-DVCPKG_TARGET_TRIPLET=arm64-osx -DAETHERKIRI_RUNTIMES_DEFAULT=OFF "
    "-DAETHERKIRI_ENABLE_INTERNAL=OFF -DBUILD_GODOT_EXTENSION=OFF "
    "-DAETHERKIRI_BUILD_KRKR_AGENT_HOST=ON\n"
    "  cmake --build out/krkr-agent --target krkr-agent-host"
)
MAX_STDERR_LINES = 400
MAX_STDERR_CHARS = 16384
MAX_DIAGNOSTICS_DEFAULT = 50
MAX_STARTUP_LOGS_DEFAULT = 80
MAX_TEXT_PREVIEW = 256


def _repo_root() -> Path:
    return Path(__file__).resolve().parents[1]


def _resolve_executable(explicit: str = "") -> Path:
    candidate = explicit.strip() or os.environ.get("KRKR_AGENT_HOST", "").strip()
    if candidate:
        path = Path(candidate).expanduser().resolve()
    else:
        path = (_repo_root() / DEFAULT_EXECUTABLE_REL).resolve()
    if not path.is_file() or not os.access(path, os.X_OK):
        raise RuntimeError(
            f"krkr-agent-host executable not found or not executable: {path}\n"
            f"Pass executable=..., set KRKR_AGENT_HOST, or build it first:\n{DEFAULT_BUILD_HINT}"
        )
    return path


def _truncate_list(items: list[Any], limit: int) -> tuple[list[Any], bool, int]:
    total = len(items)
    if limit <= 0 or total <= limit:
        return items, False, total
    return items[-limit:], True, total


def _summarize_response(
    response: dict[str, Any],
    *,
    diagnostics_limit: int = MAX_DIAGNOSTICS_DEFAULT,
    startup_logs_limit: int = MAX_STARTUP_LOGS_DEFAULT,
) -> dict[str, Any]:
    out = dict(response)
    if isinstance(out.get("diagnostics"), list):
        kept, truncated, total = _truncate_list(out["diagnostics"], diagnostics_limit)
        out["diagnostics"] = kept
        if truncated:
            out["diagnostics_truncated"] = True
            out["diagnostics_total"] = total
    if isinstance(out.get("startup_logs"), list):
        kept, truncated, total = _truncate_list(out["startup_logs"], startup_logs_limit)
        out["startup_logs"] = kept
        if truncated:
            out["startup_logs_truncated"] = True
            out["startup_logs_total"] = total
    return out


class DapClient:
    """Thread-safe loopback DAP client for krkr-agent-host."""

    def __init__(self, port: int, wakeup: threading.Event, timeout: float = 15.0) -> None:
        self._socket = socket.create_connection(("127.0.0.1", port), timeout=timeout)
        self._socket.settimeout(None)
        self._reader = self._socket.makefile("rb")
        self._wakeup = wakeup
        self._write_lock = threading.Lock()
        self._cond = threading.Condition()
        self._seq = 0
        self._responses: dict[int, dict[str, Any]] = {}
        self._events: deque[dict[str, Any]] = deque()
        self._closed = False
        self._error: Optional[str] = None
        self._thread = threading.Thread(target=self._read_loop, daemon=True)
        self._thread.start()

    def _read_loop(self) -> None:
        try:
            while True:
                headers: dict[str, str] = {}
                while True:
                    line = self._reader.readline()
                    if not line:
                        return
                    if line in (b"\r\n", b"\n"):
                        break
                    decoded = line.decode("ascii", errors="replace")
                    if ":" not in decoded:
                        continue
                    key, value = decoded.split(":", 1)
                    headers[key.strip().lower()] = value.strip()
                length_raw = headers.get("content-length")
                if not length_raw:
                    continue
                size = int(length_raw)
                payload = self._reader.read(size)
                if len(payload) != size:
                    return
                message = json.loads(payload)
                msg_type = message.get("type")
                with self._cond:
                    if msg_type == "response":
                        req_seq = int(message.get("request_seq", -1))
                        self._responses[req_seq] = message
                    elif msg_type == "event":
                        self._events.append(message)
                    self._cond.notify_all()
                if msg_type == "event":
                    self._wakeup.set()
        except Exception as exc:  # pragma: no cover - defensive transport shutdown
            with self._cond:
                self._error = str(exc)
                self._cond.notify_all()
            self._wakeup.set()
        finally:
            with self._cond:
                self._closed = True
                self._cond.notify_all()
            self._wakeup.set()

    def send(self, command: str, arguments: Optional[dict[str, Any]] = None) -> int:
        with self._write_lock:
            self._seq += 1
            seq = self._seq
            request = {
                "seq": seq,
                "type": "request",
                "command": command,
                "arguments": arguments or {},
            }
            body = json.dumps(request, separators=(",", ":")).encode("utf-8")
            frame = f"Content-Length: {len(body)}\r\n\r\n".encode("ascii") + body
            self._socket.sendall(frame)
            return seq

    def request(
        self,
        command: str,
        arguments: Optional[dict[str, Any]] = None,
        *,
        timeout: float = 15.0,
        require_success: bool = True,
    ) -> dict[str, Any]:
        seq = self.send(command, arguments)
        deadline = time.monotonic() + timeout
        with self._cond:
            while seq not in self._responses:
                if self._closed:
                    detail = self._error or "DAP server closed the connection"
                    raise RuntimeError(f"DAP '{command}' failed: {detail}")
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise TimeoutError(f"No DAP response for '{command}' (seq={seq}) within {timeout}s")
                self._cond.wait(remaining)
            message = self._responses.pop(seq)
        if require_success and not message.get("success", False):
            raise RuntimeError(f"DAP '{command}' failed: {message.get('message') or message}")
        return message

    def pop_event(self, name: Optional[str] = None) -> Optional[dict[str, Any]]:
        with self._cond:
            if name is None:
                return self._events.popleft() if self._events else None
            for idx, ev in enumerate(self._events):
                if ev.get("event") == name:
                    del self._events[idx]
                    return ev
            return None

    def wait_event(self, name: str, timeout: float = 15.0) -> dict[str, Any]:
        deadline = time.monotonic() + timeout
        with self._cond:
            while True:
                for idx, ev in enumerate(self._events):
                    if ev.get("event") == name:
                        del self._events[idx]
                        return ev
                if self._closed:
                    detail = self._error or "DAP server closed the connection"
                    raise RuntimeError(f"DAP event '{name}' never arrived: {detail}")
                remaining = deadline - time.monotonic()
                if remaining <= 0:
                    raise TimeoutError(f"No DAP '{name}' event within {timeout}s")
                self._cond.wait(remaining)

    def drain_events(self, limit: int = 100) -> list[dict[str, Any]]:
        out: list[dict[str, Any]] = []
        with self._cond:
            while self._events and (limit <= 0 or len(out) < limit):
                out.append(self._events.popleft())
        return out

    def close(self) -> None:
        try:
            self._socket.shutdown(socket.SHUT_RDWR)
        except OSError:
            pass
        try:
            self._reader.close()
        except OSError:
            pass
        try:
            self._socket.close()
        except OSError:
            pass
        self._thread.join(timeout=1.0)


class KrkrAgentSession:
    """Manages one disposable or stateful krkr-agent-host subprocess."""

    def __init__(
        self,
        default_executable: str = "",
        default_timeout: float = 30.0,
    ) -> None:
        if not 0 < default_timeout <= 600:
            raise ValueError("default_timeout must be between 0 and 600 seconds")
        self._default_executable = default_executable
        self._default_timeout = default_timeout
        self._lock = threading.RLock()
        self._process: Optional[subprocess.Popen[bytes]] = None
        self._stdout_thread: Optional[threading.Thread] = None
        self._stderr_thread: Optional[threading.Thread] = None
        self._stdout_queue: queue.Queue[Optional[str]] = queue.Queue()
        self._wakeup = threading.Event()
        self._stderr_lock = threading.Lock()
        self._stderr_lines: deque[str] = deque(maxlen=MAX_STDERR_LINES)
        self._last_stderr: list[str] = []
        self._last_exit_code: Optional[int] = None
        self._temp_dir: Optional[tempfile.TemporaryDirectory[str]] = None
        self._state_dir: Optional[Path] = None
        self._capture_dir: Optional[Path] = None
        self._game_root: Optional[Path] = None
        self._executable: Optional[Path] = None
        self._enable_repl = False
        self._dap: Optional[DapClient] = None
        self._dap_port: Optional[int] = None
        self._next_id = 1
        self._pending_action: Optional[str] = None
        self._last_ready: Optional[dict[str, Any]] = None
        self._last_exit_info: Optional[dict[str, Any]] = None

    def _stderr_snapshot(self, lines: int = 80) -> list[str]:
        with self._stderr_lock:
            current = list(self._stderr_lines)
        if not current:
            current = list(self._last_stderr)
        if lines > 0 and len(current) > lines:
            return current[-lines:]
        return current

    def _format_stderr_tail(self, lines: int = 80) -> str:
        tail = "\n".join(self._stderr_snapshot(lines))
        if len(tail) > MAX_STDERR_CHARS:
            tail = "...(truncated)...\n" + tail[-MAX_STDERR_CHARS:]
        return tail

    def _pump_stdout(self, stream: Any) -> None:
        try:
            for raw in stream:
                self._stdout_queue.put(raw.decode("utf-8", errors="replace"))
                self._wakeup.set()
        finally:
            self._stdout_queue.put(None)
            self._wakeup.set()

    def _pump_stderr(self, stream: Any) -> None:
        try:
            for raw in stream:
                text = raw.decode("utf-8", errors="replace").rstrip("\r\n")
                with self._stderr_lock:
                    self._stderr_lines.append(text)
        except Exception:
            pass

    def _require_open(self) -> subprocess.Popen[bytes]:
        if self._process is None:
            raise RuntimeError("No active krkr-agent-host session. Call krkr_open first.")
        return self._process

    def _require_dap(self) -> DapClient:
        self._require_open()
        if self._dap is None:
            raise RuntimeError(
                "DAP is disabled for this session. Reopen with krkr_open(..., enable_dap=True)."
            )
        return self._dap

    def _send_raw(self, payload: dict[str, Any]) -> int:
        process = self._require_open()
        if process.poll() is not None:
            self._raise_exited("process exited before sending command")
        req_id = self._next_id
        self._next_id += 1
        message = dict(payload)
        message["id"] = req_id
        data = (json.dumps(message, ensure_ascii=False) + "\n").encode("utf-8")
        assert process.stdin is not None
        process.stdin.write(data)
        process.stdin.flush()
        return req_id

    def _raise_exited(self, context: str) -> None:
        assert self._process is not None
        code = self._process.poll()
        if self._stderr_thread is not None:
            self._stderr_thread.join(timeout=0.3)
        tail = self._format_stderr_tail(120)
        self._last_exit_code = code
        message = f"krkr-agent-host {context} (exit_code={code})"
        if tail:
            message += f"\n--- stderr tail ---\n{tail}"
        self.close()
        raise RuntimeError(message)

    def _wait_stdout_line(self, timeout: float, *, allow_dap_stop: bool) -> dict[str, Any]:
        deadline = time.monotonic() + timeout
        while True:
            self._wakeup.clear()
            try:
                line = self._stdout_queue.get_nowait()
            except queue.Empty:
                line = ""
            if line is None:
                self._raise_exited("closed stdout unexpectedly")
            if line:
                stripped = line.strip()
                if stripped:
                    return {"kind": "response", "data": json.loads(stripped)}
                continue
            if allow_dap_stop and self._dap is not None:
                stopped = self._dap.pop_event("stopped")
                if stopped is not None:
                    return {
                        "kind": "paused",
                        "stopped_event": stopped,
                        "dap_events": self._dap.drain_events(),
                    }
            process = self._process
            if process is None:
                raise RuntimeError("krkr-agent-host session was closed")
            if process.poll() is not None and self._stdout_queue.empty():
                self._raise_exited("exited before writing response")
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                raise TimeoutError(
                    f"Timed out after {timeout}s waiting for krkr-agent-host response "
                    f"(pending_action={self._pending_action})"
                )
            self._wakeup.wait(min(remaining, 0.25))

    def open(
        self,
        game_root: str,
        *,
        startup_script: str = "",
        enable_repl: bool = True,
        enable_dap: bool = False,
        state_dir: str = "",
        executable: str = "",
        startup_timeout: float = 60.0,
    ) -> dict[str, Any]:
        if not 1 <= startup_timeout <= 600:
            raise ValueError("startup_timeout must be between 1 and 600 seconds")
        root_path = Path(game_root).expanduser().resolve()
        if not root_path.exists():
            raise ValueError(f"game_root does not exist: {root_path}")
        exe_path = _resolve_executable(executable or self._default_executable)

        with self._lock:
            self.close()
            self._last_stderr = []
            self._last_exit_code = None
            with self._stderr_lock:
                self._stderr_lines.clear()
            self._stdout_queue = queue.Queue()
            self._wakeup.clear()
            self._next_id = 1
            self._pending_action = None

            self._temp_dir = tempfile.TemporaryDirectory(prefix="krkr-agent-mcp-")
            temp_path = Path(self._temp_dir.name)
            if state_dir.strip():
                chosen_state = Path(state_dir).expanduser().resolve()
                chosen_state.mkdir(parents=True, exist_ok=True)
            else:
                chosen_state = temp_path / "state"
                chosen_state.mkdir(parents=True, exist_ok=True)
            capture_dir = temp_path / "captures"
            capture_dir.mkdir(parents=True, exist_ok=True)

            cmd = [str(exe_path), str(root_path), str(chosen_state), str(capture_dir)]
            if startup_script.strip():
                cmd.append(startup_script.strip())
            if enable_repl:
                cmd.append("--enable-repl")
            if enable_dap:
                cmd.extend(["--dap-port", "0"])

            self._game_root = root_path
            self._executable = exe_path
            self._state_dir = chosen_state
            self._capture_dir = capture_dir
            self._enable_repl = enable_repl

            try:
                self._process = subprocess.Popen(
                    cmd,
                    stdin=subprocess.PIPE,
                    stdout=subprocess.PIPE,
                    stderr=subprocess.PIPE,
                    bufsize=0,
                )
                assert self._process.stdout is not None
                assert self._process.stderr is not None
                self._stdout_thread = threading.Thread(
                    target=self._pump_stdout, args=(self._process.stdout,), daemon=True
                )
                self._stderr_thread = threading.Thread(
                    target=self._pump_stderr, args=(self._process.stderr,), daemon=True
                )
                self._stdout_thread.start()
                self._stderr_thread.start()

                outcome = self._wait_stdout_line(startup_timeout, allow_dap_stop=False)
                ready = outcome["data"]
                if not ready.get("ok") or ready.get("type") != "ready":
                    raise RuntimeError(f"Unexpected ready payload: {ready}")

                if enable_dap:
                    port = ready.get("dap_port")
                    if not isinstance(port, int) or port <= 0:
                        raise RuntimeError(f"krkr-agent-host did not expose a DAP port: {ready}")
                    self._dap_port = port
                    self._dap = DapClient(port, self._wakeup, timeout=15.0)
                    self._dap.request("initialize", {"adapterID": "aether-krkr"})
                    self._dap.wait_event("initialized", timeout=15.0)
                    self._dap.request("attach", {"program": str(root_path)})
                    self._dap.request("configurationDone")

                self._last_ready = ready
                summary = _summarize_response(ready)
                summary["session"] = self.status()
                return summary
            except BaseException:
                with self._stderr_lock:
                    if self._stderr_lines:
                        self._last_stderr = list(self._stderr_lines)
                self.close()
                raise

    def status(self) -> dict[str, Any]:
        with self._lock:
            running = self._process is not None and self._process.poll() is None
            return {
                "open": self._process is not None,
                "running": running,
                "game_root": str(self._game_root) if self._game_root else None,
                "state_dir": str(self._state_dir) if self._state_dir else None,
                "capture_dir": str(self._capture_dir) if self._capture_dir else None,
                "executable": str(self._executable) if self._executable else None,
                "enable_repl": self._enable_repl,
                "dap_port": self._dap_port,
                "pending_action": self._pending_action,
                "last_exit_code": self._last_exit_code,
            }

    def action(
        self,
        payload: dict[str, Any],
        *,
        timeout: Optional[float] = None,
        allow_dap_stop: bool = True,
    ) -> dict[str, Any]:
        action_name = str(payload.get("action", ""))
        wait_timeout = self._default_timeout if timeout is None else timeout
        if not 0 < wait_timeout <= 600:
            raise ValueError("timeout must be between 0 and 600 seconds")
        with self._lock:
            self._require_open()
            if self._pending_action is not None:
                raise RuntimeError(
                    f"Action '{self._pending_action}' is paused at a debugger breakpoint. "
                    "Inspect state with krkr_dap_inspect, then resume with krkr_dap_control "
                    "(continue/next/stepIn/stepOut) or close the session."
                )
            self._send_raw(payload)
            self._pending_action = action_name
            outcome = self._wait_stdout_line(wait_timeout, allow_dap_stop=allow_dap_stop)
            if outcome["kind"] == "paused":
                return {
                    "ok": True,
                    "paused": True,
                    "pending_action": action_name,
                    "stopped_event": outcome["stopped_event"],
                    "dap_events": outcome["dap_events"],
                    "hint": (
                        "Execution paused at a DAP breakpoint/exception. Use krkr_dap_inspect "
                        "to inspect stack/scopes/variables/evaluate, then krkr_dap_control to resume."
                    ),
                }
            self._pending_action = None
            data = _summarize_response(outcome["data"])
            if self._dap is not None:
                events = self._dap.drain_events()
                if events:
                    data["dap_events"] = events
            return data

    def logs(self, lines: int = 80, drain_runtime: bool = False) -> dict[str, Any]:
        if not 1 <= lines <= MAX_STDERR_LINES:
            raise ValueError(f"lines must be between 1 and {MAX_STDERR_LINES}")
        with self._lock:
            result: dict[str, Any] = {
                "ok": True,
                "session": self.status(),
                "stderr_lines": self._stderr_snapshot(lines),
            }
            if drain_runtime and self._process is not None and self._pending_action is None:
                observed = self.action({"action": "observe", "capture": False}, allow_dap_stop=False)
                for key in ("plugin_debug", "modals", "diagnostics", "startup_logs",
                            "diagnostics_truncated", "diagnostics_total",
                            "startup_logs_truncated", "startup_logs_total"):
                    if key in observed:
                        result[key] = observed[key]
            elif drain_runtime and self._pending_action is not None:
                result["warning"] = (
                    f"Skipped draining runtime logs while '{self._pending_action}' is paused at a breakpoint."
                )
            return result

    def dap_breakpoints(
        self,
        op: Literal["set_line", "set_exception"],
        *,
        source_path: str = "",
        breakpoints: Optional[list[dict[str, Any]]] = None,
        filters: Optional[list[str]] = None,
    ) -> dict[str, Any]:
        with self._lock:
            dap = self._require_dap()
            if op == "set_line":
                if not source_path.strip():
                    raise ValueError("source_path is required when op='set_line'")
                resolved = Path(source_path).expanduser().resolve()
                bp_list = breakpoints or []
                return dap.request(
                    "setBreakpoints",
                    {
                        "source": {"name": resolved.name, "path": str(resolved)},
                        "breakpoints": bp_list,
                    },
                )
            if op == "set_exception":
                return dap.request("setExceptionBreakpoints", {"filters": filters or []})
            raise ValueError(f"Unsupported DAP breakpoints op: {op}")

    def dap_inspect(
        self,
        op: Literal["stack_trace", "scopes", "variables", "evaluate", "exception_info", "events"],
        *,
        thread_id: int = 1,
        frame_id: Optional[int] = None,
        variables_reference: Optional[int] = None,
        expression: str = "",
        context: str = "watch",
    ) -> dict[str, Any]:
        with self._lock:
            dap = self._require_dap()
            if op == "stack_trace":
                return dap.request("stackTrace", {"threadId": thread_id})
            if op == "scopes":
                if frame_id is None:
                    raise ValueError("frame_id is required when op='scopes'")
                return dap.request("scopes", {"frameId": frame_id})
            if op == "variables":
                if variables_reference is None:
                    raise ValueError("variables_reference is required when op='variables'")
                return dap.request("variables", {"variablesReference": variables_reference})
            if op == "evaluate":
                if not expression:
                    raise ValueError("expression is required when op='evaluate'")
                args: dict[str, Any] = {"expression": expression, "context": context}
                if frame_id is not None:
                    args["frameId"] = frame_id
                return dap.request("evaluate", args)
            if op == "exception_info":
                return dap.request("exceptionInfo", {"threadId": thread_id})
            if op == "events":
                return {"ok": True, "events": dap.drain_events()}
            raise ValueError(f"Unsupported DAP inspect op: {op}")

    def dap_control(
        self,
        op: Literal["continue", "next", "stepIn", "stepOut", "pause"],
        *,
        thread_id: int = 1,
        timeout: Optional[float] = None,
    ) -> dict[str, Any]:
        wait_timeout = self._default_timeout if timeout is None else timeout
        with self._lock:
            dap = self._require_dap()
            dap_response = dap.request(op, {"threadId": thread_id})
            if op == "pause":
                try:
                    stopped = dap.wait_event("stopped", timeout=min(wait_timeout, 5.0))
                except TimeoutError:
                    return {"ok": True, "dap_response": dap_response, "dap_events": dap.drain_events()}
                return {
                    "ok": True,
                    "paused": True,
                    "dap_response": dap_response,
                    "stopped_event": stopped,
                    "dap_events": dap.drain_events(),
                }
            if self._pending_action is not None:
                outcome = self._wait_stdout_line(wait_timeout, allow_dap_stop=True)
                if outcome["kind"] == "paused":
                    return {
                        "ok": True,
                        "paused": True,
                        "pending_action": self._pending_action,
                        "dap_response": dap_response,
                        "stopped_event": outcome["stopped_event"],
                        "dap_events": outcome["dap_events"],
                    }
                finished = self._pending_action
                self._pending_action = None
                data = _summarize_response(outcome["data"])
                data["resumed_action"] = finished
                data["dap_response"] = dap_response
                events = dap.drain_events()
                if events:
                    data["dap_events"] = events
                return data
            return {"ok": True, "dap_response": dap_response, "dap_events": dap.drain_events()}

    def close(self) -> dict[str, Any]:
        with self._lock:
            process = self._process
            dap = self._dap
            temp_dir = self._temp_dir
            pending = self._pending_action
            self._process = None
            self._dap = None
            self._dap_port = None
            self._temp_dir = None
            self._pending_action = None

            if dap is not None:
                dap.close()
            if process is not None:
                try:
                    if process.poll() is None and pending is None and process.stdin is not None:
                        process.stdin.write(b'{"id":0,"action":"quit"}\n')
                        process.stdin.flush()
                        process.wait(timeout=3.0)
                except (BrokenPipeError, OSError, subprocess.TimeoutExpired):
                    pass
                if process.poll() is None:
                    process.terminate()
                    try:
                        process.wait(timeout=3.0)
                    except subprocess.TimeoutExpired:
                        process.kill()
                        process.wait(timeout=3.0)
                for stream in (process.stdin, process.stdout, process.stderr):
                    if stream is not None:
                        try:
                            stream.close()
                        except OSError:
                            pass
                if self._stdout_thread is not None:
                    self._stdout_thread.join(timeout=1.0)
                if self._stderr_thread is not None:
                    self._stderr_thread.join(timeout=1.0)
                self._last_exit_code = process.returncode
            with self._stderr_lock:
                if self._stderr_lines:
                    self._last_stderr = list(self._stderr_lines)
            self._stdout_thread = None
            self._stderr_thread = None
            if temp_dir is not None:
                temp_dir.cleanup()
            return {"ok": True, "closed": True, "last_exit_code": self._last_exit_code}


def _build_capture_rect(
    crop_x: Optional[int],
    crop_y: Optional[int],
    crop_width: Optional[int],
    crop_height: Optional[int],
) -> Optional[dict[str, int]]:
    values = (crop_x, crop_y, crop_width, crop_height)
    if all(v is None for v in values):
        return None
    if any(v is None for v in values):
        raise ValueError("Provide all four crop_x, crop_y, crop_width, crop_height values or none")
    return {
        "x": int(crop_x),  # type: ignore[arg-type]
        "y": int(crop_y),  # type: ignore[arg-type]
        "width": int(crop_width),  # type: ignore[arg-type]
        "height": int(crop_height),  # type: ignore[arg-type]
    }


def _format_result(data: dict[str, Any], *, include_image: bool = False) -> Any:
    text = json.dumps(data, ensure_ascii=False)
    if not include_image:
        return text
    obs = data.get("observation")
    if not isinstance(obs, dict) or not obs.get("captured"):
        return text
    image_path = obs.get("image_path")
    if not image_path:
        return text
    path = Path(image_path)
    if not path.is_file():
        return text
    from mcp.server.fastmcp import Image

    return [text, Image(data=path.read_bytes(), format="png")]


def create_server(session: KrkrAgentSession) -> Any:
    from mcp.server.fastmcp import FastMCP

    mcp = FastMCP("krkr_agent_mcp")

    @mcp.tool(
        name="krkr_open",
        annotations={
            "title": "Open KiriKiri Game in Agent Host",
            "readOnlyHint": False,
            "destructiveHint": False,
            "idempotentHint": False,
            "openWorldHint": False,
        },
    )
    def krkr_open(
        game_root: str,
        startup_script: str = "",
        enable_repl: bool = True,
        enable_dap: bool = False,
        state_dir: str = "",
        executable: str = "",
        startup_timeout: float = 60.0,
    ) -> str:
        """Launch krkr-agent-host on a local KiriKiri game directory (replaces any active session).

        Note: krkr-agent-host runs headless with the debug_cpu renderer and typically
        AETHERKIRI_ENABLE_INTERNAL=OFF unless built otherwise. On startup failure, the error
        includes exit_code and the captured stderr tail (including plugin registration errors).
        """
        data = session.open(
            game_root,
            startup_script=startup_script,
            enable_repl=enable_repl,
            enable_dap=enable_dap,
            state_dir=state_dir,
            executable=executable,
            startup_timeout=startup_timeout,
        )
        return json.dumps(data, ensure_ascii=False)

    @mcp.tool(
        name="krkr_close",
        annotations={
            "title": "Close KiriKiri Agent Session",
            "readOnlyHint": False,
            "destructiveHint": False,
            "idempotentHint": True,
            "openWorldHint": False,
        },
    )
    def krkr_close() -> str:
        """Close the active krkr-agent-host session and delete temporary capture/state dirs."""
        return json.dumps(session.close(), ensure_ascii=False)

    @mcp.tool(
        name="krkr_observe",
        annotations={
            "title": "Observe Current Frame and Runtime State",
            "readOnlyHint": True,
            "destructiveHint": False,
            "idempotentHint": False,
            "openWorldHint": False,
        },
    )
    def krkr_observe(
        capture: bool = True,
        include_image: bool = True,
        crop_x: Optional[int] = None,
        crop_y: Optional[int] = None,
        crop_width: Optional[int] = None,
        crop_height: Optional[int] = None,
    ) -> Any:
        """Inspect the current frame, plugin_debug, modals, diagnostics, and startup logs without advancing.

        Set include_image=False when you only need metadata/logs. Supply all four crop_* parameters
        to capture a sub-rectangle.
        """
        payload: dict[str, Any] = {"action": "observe", "capture": capture}
        rect = _build_capture_rect(crop_x, crop_y, crop_width, crop_height)
        if rect is not None:
            payload["capture_rect"] = rect
        data = session.action(payload, allow_dap_stop=False)
        return _format_result(data, include_image=include_image and capture)

    @mcp.tool(
        name="krkr_tick",
        annotations={
            "title": "Advance KiriKiri Simulation Frames",
            "readOnlyHint": False,
            "destructiveHint": False,
            "idempotentHint": False,
            "openWorldHint": False,
        },
    )
    def krkr_tick(
        frames: int = 1,
        delta_ms: int = 16,
        capture: bool = True,
        include_image: bool = False,
    ) -> Any:
        """Advance the runtime deterministically by frames * delta_ms milliseconds."""
        if not 1 <= frames <= 10000:
            raise ValueError("frames must be between 1 and 10000")
        if not 1 <= delta_ms <= 1000:
            raise ValueError("delta_ms must be between 1 and 1000")
        data = session.action(
            {"action": "tick", "frames": frames, "delta_ms": delta_ms, "capture": capture}
        )
        return _format_result(data, include_image=include_image and capture)

    @mcp.tool(
        name="krkr_pointer",
        annotations={
            "title": "Send Pointer Input",
            "readOnlyHint": False,
            "destructiveHint": False,
            "idempotentHint": False,
            "openWorldHint": False,
        },
    )
    def krkr_pointer(
        op: Literal["click", "move", "down", "up", "scroll"],
        x: float,
        y: float,
        button: int = 0,
        modifiers: int = 0,
        delta_x: float = 0.0,
        delta_y: float = 0.0,
        capture: bool = True,
        include_image: bool = False,
    ) -> Any:
        """Send pointer input in engine surface coordinates (default 1280x720)."""
        action_map = {
            "click": "click",
            "move": "mouse_move",
            "down": "mouse_down",
            "up": "mouse_up",
            "scroll": "scroll",
        }
        payload: dict[str, Any] = {
            "action": action_map[op],
            "x": x,
            "y": y,
            "capture": capture,
        }
        if op in ("click", "down", "up"):
            payload["button"] = button
        if op != "scroll":
            payload["modifiers"] = modifiers
        else:
            payload["delta_x"] = delta_x
            payload["delta_y"] = delta_y
        data = session.action(payload)
        return _format_result(data, include_image=include_image and capture)

    @mcp.tool(
        name="krkr_keyboard",
        annotations={
            "title": "Send Keyboard or Unicode Text Input",
            "readOnlyHint": False,
            "destructiveHint": False,
            "idempotentHint": False,
            "openWorldHint": False,
        },
    )
    def krkr_keyboard(
        op: Literal["press", "down", "up", "text"],
        key_code: int = 0,
        modifiers: int = 0,
        text: str = "",
        capture: bool = True,
        include_image: bool = False,
    ) -> Any:
        """Send a Windows virtual key code (press/down/up) or UTF-8 text input."""
        if op == "text":
            payload: dict[str, Any] = {"action": "text", "text": text, "capture": capture}
        else:
            action_map = {"press": "press_key", "down": "key_down", "up": "key_up"}
            payload = {
                "action": action_map[op],
                "key_code": key_code,
                "modifiers": modifiers,
                "capture": capture,
            }
        data = session.action(payload)
        return _format_result(data, include_image=include_image and capture)

    @mcp.tool(
        name="krkr_a11y_tree",
        annotations={
            "title": "Read Accessibility Layer Tree",
            "readOnlyHint": True,
            "destructiveHint": False,
            "idempotentHint": True,
            "openWorldHint": False,
        },
    )
    def krkr_a11y_tree(
        include_hidden: bool = False,
        limit: int = 100,
        offset: int = 0,
    ) -> str:
        """Return a paginated snapshot of live window layers (names, roles, bounds, hints, values)."""
        if not 1 <= limit <= 500:
            raise ValueError("limit must be between 1 and 500")
        if offset < 0:
            raise ValueError("offset must be >= 0")
        data = session.action(
            {"action": "a11y_tree", "include_hidden": include_hidden, "capture": False},
            allow_dap_stop=False,
        )
        if data.get("ok") and isinstance(data.get("accessibility_tree"), dict):
            windows = data["accessibility_tree"].get("windows") or []
            if windows and isinstance(windows[0].get("tree", {}).get("nodes"), list):
                nodes = windows[0]["tree"]["nodes"]
                total = len(nodes)
                sliced = nodes[offset: offset + limit]
                windows[0]["tree"]["nodes"] = sliced
                data["pagination"] = {
                    "total": total,
                    "count": len(sliced),
                    "offset": offset,
                    "has_more": offset + len(sliced) < total,
                    "next_offset": offset + len(sliced) if offset + len(sliced) < total else None,
                }
        return json.dumps(data, ensure_ascii=False)

    @mcp.tool(
        name="krkr_a11y_action",
        annotations={
            "title": "Perform Accessibility Action",
            "readOnlyHint": False,
            "destructiveHint": False,
            "idempotentHint": False,
            "openWorldHint": False,
        },
    )
    def krkr_a11y_action(
        node_id: str,
        op: Literal["focus", "click", "increment", "decrement", "set_value"],
        arg: str = "",
        capture: bool = True,
        include_image: bool = False,
    ) -> Any:
        """Dispatch focus/click/increment/decrement/set_value to an accessibility node ID (e.g. layer:ok_btn)."""
        data = session.action(
            {"action": "a11y_action", "node_id": node_id, "op": op, "arg": arg, "capture": capture}
        )
        return _format_result(data, include_image=include_image and capture)

    @mcp.tool(
        name="krkr_set_modal_reply",
        annotations={
            "title": "Queue Next Modal Reply",
            "readOnlyHint": False,
            "destructiveHint": False,
            "idempotentHint": False,
            "openWorldHint": False,
        },
    )
    def krkr_set_modal_reply(
        modal_type: Literal["any", "message_box", "input_box", "file_selector"] = "any",
        button: Optional[int] = None,
        text: Optional[str] = None,
        path: Optional[str] = None,
        cancel: bool = False,
    ) -> str:
        """Pre-queue the response for the next intercepted message box, input box, or file selector."""
        payload: dict[str, Any] = {
            "action": "set_modal_reply",
            "type": modal_type,
            "cancel": cancel,
            "capture": False,
        }
        if button is not None:
            payload["button"] = button
        if text is not None:
            payload["text"] = text
        if path is not None:
            payload["path"] = path
        data = session.action(payload, allow_dap_stop=False)
        return json.dumps(data, ensure_ascii=False)

    @mcp.tool(
        name="krkr_repl",
        annotations={
            "title": "Evaluate TJS2 Expression or Script",
            "readOnlyHint": False,
            "destructiveHint": False,
            "idempotentHint": False,
            "openWorldHint": False,
        },
    )
    def krkr_repl(
        code: str,
        mode: Literal["auto", "expression", "script"] = "auto",
        depth: int = 4,
        compact: bool = False,
        capture: bool = False,
        include_image: bool = False,
    ) -> Any:
        """Execute TJS2 on the engine owner thread (requires enable_repl=True on krkr_open)."""
        if not 0 <= depth <= 16:
            raise ValueError("depth must be between 0 and 16")
        data = session.action(
            {
                "action": "repl",
                "code": code,
                "mode": mode,
                "depth": depth,
                "compact": compact,
                "capture": capture,
            }
        )
        return _format_result(data, include_image=include_image and capture)

    @mcp.tool(
        name="krkr_watch",
        annotations={
            "title": "Manage TJS Watch Expressions",
            "readOnlyHint": False,
            "destructiveHint": False,
            "idempotentHint": False,
            "openWorldHint": False,
        },
    )
    def krkr_watch(
        op: Literal["list", "add", "edit", "remove", "clear", "eval"] = "list",
        expr: str = "",
        watch_id: Optional[int] = None,
        eval_all: bool = False,
    ) -> str:
        """Add, edit, remove, list, clear, or evaluate persistent TJS2 watch expressions."""
        payload: dict[str, Any] = {"action": "watch", "op": op, "capture": False}
        if expr:
            payload["expr"] = expr
        if watch_id is not None:
            payload["watch_id"] = watch_id
        if op == "list":
            payload["eval"] = eval_all
        data = session.action(payload, allow_dap_stop=False)
        return json.dumps(data, ensure_ascii=False)

    @mcp.tool(
        name="krkr_logs",
        annotations={
            "title": "Read Captured Stderr and Runtime Logs",
            "readOnlyHint": True,
            "destructiveHint": False,
            "idempotentHint": False,
            "openWorldHint": False,
        },
    )
    def krkr_logs(lines: int = 80, drain_runtime: bool = False) -> str:
        """Read the captured stderr ring buffer (works even after a failed krkr_open).

        Set drain_runtime=True to also fetch plugin_debug, modals, diagnostics, and startup_logs.
        """
        return json.dumps(session.logs(lines=lines, drain_runtime=drain_runtime), ensure_ascii=False)

    @mcp.tool(
        name="krkr_memory_stats",
        annotations={
            "title": "Read Engine Memory Statistics",
            "readOnlyHint": True,
            "destructiveHint": False,
            "idempotentHint": True,
            "openWorldHint": False,
        },
    )
    def krkr_memory_stats() -> str:
        """Read memory usage, cache sizes, hit/miss counts, and process footprint."""
        return json.dumps(
            session.action({"action": "memory_stats", "capture": False}, allow_dap_stop=False),
            ensure_ascii=False,
        )

    @mcp.tool(
        name="krkr_set_event_disabled",
        annotations={
            "title": "Toggle System Event Delivery",
            "readOnlyHint": False,
            "destructiveHint": False,
            "idempotentHint": True,
            "openWorldHint": False,
        },
    )
    def krkr_set_event_disabled(disabled: bool) -> str:
        """Enable or disable KiriKiri system event delivery."""
        return json.dumps(
            session.action(
                {"action": "set_event_disabled", "disabled": disabled, "capture": False},
                allow_dap_stop=False,
            ),
            ensure_ascii=False,
        )

    @mcp.tool(
        name="krkr_dap_breakpoints",
        annotations={
            "title": "Configure DAP Breakpoints",
            "readOnlyHint": False,
            "destructiveHint": False,
            "idempotentHint": True,
            "openWorldHint": False,
        },
    )
    def krkr_dap_breakpoints(
        op: Literal["set_line", "set_exception"],
        source_path: str = "",
        breakpoints: Optional[list[dict[str, Any]]] = None,
        filters: Optional[list[str]] = None,
    ) -> str:
        """Set line breakpoints (supports condition/logMessage) or exception filters (e.g. ['uncaught'])."""
        return json.dumps(
            session.dap_breakpoints(
                op,
                source_path=source_path,
                breakpoints=breakpoints,
                filters=filters,
            ),
            ensure_ascii=False,
        )

    @mcp.tool(
        name="krkr_dap_inspect",
        annotations={
            "title": "Inspect Paused DAP State",
            "readOnlyHint": True,
            "destructiveHint": False,
            "idempotentHint": False,
            "openWorldHint": False,
        },
    )
    def krkr_dap_inspect(
        op: Literal["stack_trace", "scopes", "variables", "evaluate", "exception_info", "events"],
        thread_id: int = 1,
        frame_id: Optional[int] = None,
        variables_reference: Optional[int] = None,
        expression: str = "",
        context: str = "watch",
    ) -> str:
        """Inspect stack frames, scopes, nested variables, expressions, exceptionInfo, or pending DAP events."""
        return json.dumps(
            session.dap_inspect(
                op,
                thread_id=thread_id,
                frame_id=frame_id,
                variables_reference=variables_reference,
                expression=expression,
                context=context,
            ),
            ensure_ascii=False,
        )

    @mcp.tool(
        name="krkr_dap_control",
        annotations={
            "title": "Control DAP Execution",
            "readOnlyHint": False,
            "destructiveHint": False,
            "idempotentHint": False,
            "openWorldHint": False,
        },
    )
    def krkr_dap_control(
        op: Literal["continue", "next", "stepIn", "stepOut", "pause"],
        thread_id: int = 1,
        timeout: Optional[float] = None,
    ) -> str:
        """Resume, step, or pause the DAP target. When an action was paused, resuming returns the next stop or action result."""
        return json.dumps(
            session.dap_control(op, thread_id=thread_id, timeout=timeout),
            ensure_ascii=False,
        )

    return mcp


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--executable",
        default="",
        help=f"Path to krkr-agent-host (default: $KRKR_AGENT_HOST or {DEFAULT_EXECUTABLE_REL})",
    )
    parser.add_argument(
        "--timeout",
        type=float,
        default=30.0,
        help="Default per-action timeout in seconds (default: 30)",
    )
    args = parser.parse_args()
    session = KrkrAgentSession(default_executable=args.executable, default_timeout=args.timeout)
    mcp = create_server(session)
    try:
        mcp.run(transport="stdio")
    finally:
        session.close()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
