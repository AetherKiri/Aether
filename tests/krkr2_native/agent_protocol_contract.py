import json
import select
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import time
from pathlib import Path


class DapClient:
    def __init__(self, port):
        self.socket = socket.create_connection(("127.0.0.1", port), timeout=15)
        self.reader = self.socket.makefile("rb")
        self.sequence = 0
        self.events = []

    def close(self):
        self.reader.close()
        self.socket.close()

    def send(self, command, arguments=None):
        self.sequence += 1
        request = {
            "seq": self.sequence,
            "type": "request",
            "command": command,
            "arguments": arguments or {},
        }
        body = json.dumps(request, separators=(",", ":")).encode()
        self.socket.sendall(f"Content-Length: {len(body)}\r\n\r\n".encode() + body)
        return self.sequence

    def read(self):
        headers = {}
        while True:
            line = self.reader.readline()
            if not line:
                raise RuntimeError("DAP server closed the connection")
            if line in (b"\r\n", b"\n"):
                break
            key, value = line.decode("ascii").split(":", 1)
            headers[key.lower()] = value.strip()
        size = int(headers["content-length"])
        payload = self.reader.read(size)
        if len(payload) != size:
            raise RuntimeError("DAP frame ended early")
        return json.loads(payload)

    def response(self, request_seq, require_success=True):
        deadline = time.monotonic() + 15
        while time.monotonic() < deadline:
            message = self.read()
            if message.get("type") == "event":
                self.events.append(message)
                continue
            if (message.get("type") == "response" and
                    message.get("request_seq") == request_seq):
                if require_success and not message.get("success", False):
                    raise AssertionError(message)
                return message
        raise TimeoutError(f"no DAP response for request {request_seq}")

    def event(self, name):
        for idx, ev in enumerate(self.events):
            if ev.get("event") == name:
                return self.events.pop(idx)
        deadline = time.monotonic() + 15
        while time.monotonic() < deadline:
            message = self.read()
            if message.get("type") == "event" and message.get("event") == name:
                return message
            if message.get("type") == "event":
                self.events.append(message)
        raise TimeoutError(f"no DAP {name} event")


def read_jsonline(stream, process, timeout=30):
    ready, _, _ = select.select([stream], [], [], timeout)
    if not ready:
        raise TimeoutError("Agent host did not write a JSONL response")
    line = stream.readline()
    if not line:
        raise RuntimeError(f"Agent host exited with {process.poll()}")
    return json.loads(line)


def send_action(process, payload):
    process.stdin.write(json.dumps(payload) + "\n")
    process.stdin.flush()
    return read_jsonline(process.stdout, process)


def read_png_dimensions(path):
    data = Path(path).read_bytes()
    assert data[:8] == b"\x89PNG\r\n\x1a\n"
    assert data[12:16] == b"IHDR"
    return struct.unpack(">II", data[16:24])


def check_transition_updates(req):
    # Stop the clock halfway through a fade. Only child-layer writes can
    # change the captured area, including writes to the hidden incoming page.
    def frame(code):
        result = req({"action": "repl", "mode": "auto", "code": code, "capture": False})
        assert result["ok"], result
        shot = req({"action": "tick", "frames": 4, "capture": True,
                    "capture_rect": {"x": 4, "y": 4, "width": 8, "height": 8}})
        return Path(shot["observation"]["image_path"]).read_bytes()

    start = frame("""
        function page(parent, show, color) {
            var layer = new Layer(global.mainWindow, parent);
            layer.setSize(32, 32);
            layer.setImageSize(32, 32);
            layer.type = ltOpaque;
            layer.fillRect(0, 0, 32, 32, color);
            layer.visible = show;
            return layer;
        }
        global.fadeTick = 0;
        global.outPage = page(global.mainWindow.primary, true, 0);
        global.inPage = page(global.mainWindow.primary, false, 0);
        global.outText = page(global.outPage, true, 0xff0000);
        global.inText = page(global.inPage, true, 0x0000ff);
        global.outPage.beginTransition("crossfade", true, global.inPage,
            %[time:1000, callback:function() { return global.fadeTick; }]);
    """)
    halfway = frame("fadeTick = 500")
    assert halfway != start
    assert frame("fadeTick") == halfway
    incoming = frame("inText.fillRect(0, 0, 32, 32, 0x00ff00)")
    assert incoming != halfway, "incoming child was frozen during the fade"
    outgoing = frame("outText.fillRect(0, 0, 32, 32, 0xffffff)")
    assert outgoing != incoming, "outgoing child was frozen during the fade"
    assert frame("fadeTick = 1010") != outgoing


def main():
    executable = Path(sys.argv[1]).resolve()
    fixture = Path(sys.argv[2]).resolve()
    startup_lines = (fixture / "startup.tjs").read_text(encoding="utf-8").splitlines()
    breakpoint_line = next(
        index for index, line in enumerate(startup_lines, 1)
        if "global.advanceKAGPage();" in line
    )
    inner_calc_line = next(
        index for index, line in enumerate(startup_lines, 1)
        if "INNER_CALC_BP" in line
    )

    with tempfile.TemporaryDirectory(prefix="krkr-agent-contract-") as temp:
        temp = Path(temp)
        game_root = temp / "game"
        shutil.copytree(fixture, game_root)
        process = subprocess.Popen(
            [str(executable), str(game_root), str(temp / "state"),
             str(temp / "captures"), "--enable-repl", "--dap-port", "0"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            bufsize=1,
        )
        dap = None
        next_id = 1

        def req(payload):
            nonlocal next_id
            payload = dict(payload)
            payload["id"] = next_id
            next_id += 1
            return send_action(process, payload)

        try:
            ready = read_jsonline(process.stdout, process)
            assert ready["type"] == "ready" and ready["ok"]
            dap = DapClient(ready["dap_port"])

            # 1. Existing DAP initialize + line breakpoint contract.
            init_resp = dap.response(dap.send("initialize", {"adapterID": "aether-krkr"}))
            assert init_resp["body"]["supportsConditionalBreakpoints"]
            assert init_resp["body"]["supportsLogPoints"]
            assert init_resp["body"]["supportsExceptionInfoRequest"]
            dap.event("initialized")
            dap.response(dap.send("attach", {"program": str(game_root)}))
            bp_result = dap.response(dap.send("setBreakpoints", {
                "source": {"name": "startup.tjs",
                           "path": str(game_root / "startup.tjs")},
                "breakpoints": [{"line": breakpoint_line}],
            }))
            assert bp_result["body"]["breakpoints"][0]["verified"]
            dap.response(dap.send("configurationDone"))

            process.stdin.write(json.dumps({
                "id": next_id, "action": "click", "x": 640, "y": 360,
            }) + "\n")
            next_id += 1
            process.stdin.flush()
            stopped = dap.event("stopped")
            assert stopped["body"]["reason"] == "breakpoint"

            evaluated = dap.response(dap.send("evaluate", {
                "expression": "currentPage", "context": "watch",
            }))
            assert evaluated["body"]["result"] == "1", evaluated
            dap.response(dap.send("continue", {"threadId": 1}))
            click_result = read_jsonline(process.stdout, process)
            assert click_result["ok"]

            # 2. REPL pretty print & auto mode.
            repl_result = req({"action": "repl", "code": "currentPage"})
            assert repl_result["repl_result"]["value"] == "2", repl_result

            pp_result = req({
                "action": "repl",
                "code": "%['nums' => [1, 2, 3], 'label' => 'hi']",
                "depth": 2,
                "compact": True,
            })
            assert "[1, 2, 3]" in pp_result["repl_result"]["value"], pp_result

            cyc_result = req({
                "action": "repl",
                "mode": "auto",
                "code": "var c = %[]; c.self = c; return Debug.prettyPrint(c, 3, true);",
            })
            assert cyc_result["ok"] and "(recursion)" in cyc_result["repl_result"]["value"], cyc_result

            # 3. Split input primitives & button/modifier forwarding.
            assert req({"action": "mouse_move", "x": 123, "y": 45, "capture": False})["ok"]
            assert req({"action": "mouse_down", "x": 123, "y": 45, "button": 1, "capture": False})["ok"]
            assert req({"action": "mouse_up", "x": 123, "y": 45, "button": 1, "capture": False})["ok"]
            assert req({"action": "key_down", "key_code": 65, "capture": False})["ok"]
            assert req({"action": "key_up", "key_code": 65, "capture": False})["ok"]
            state_check = req({
                "action": "repl",
                "capture": False,
                "code": "mainWindow.lastMouseMove + '|' + mainWindow.lastMouseButton + '|' + mainWindow.mouseDownCount + '|' + mainWindow.mouseUpCount + '|' + mainWindow.lastKeyDown + '|' + mainWindow.lastKeyUp",
            })
            assert state_check["repl_result"]["value"] == '"123,45|1|2|2|65|65"', state_check

            # 4. capture: false & capture_rect crop verification.
            assert state_check["observation"]["captured"] is False
            assert "image_path" not in state_check["observation"]
            crop_res = req({
                "action": "observe",
                "capture_rect": {"x": 10, "y": 20, "width": 64, "height": 48},
            })
            assert crop_res["observation"]["captured"] is True
            assert crop_res["observation"]["width"] == 64
            assert crop_res["observation"]["height"] == 48
            assert read_png_dimensions(crop_res["observation"]["image_path"]) == (64, 48)

            # 5. Modal interception (inform, inputString, selectFile) & non-fatal event exception.
            assert req({"action": "set_modal_reply", "type": "message_box", "button": 0, "capture": False})["ok"]
            inform_res = req({"action": "repl", "code": "triggerInformModal()", "capture": False})
            assert inform_res["ok"], inform_res
            assert any(m["type"] == "message_box" and m["caption"] == "Notice"
                       for m in inform_res["modals"]), inform_res["modals"]

            assert req({"action": "set_modal_reply", "type": "input_box", "text": "Alice", "button": 0, "capture": False})["ok"]
            input_res = req({"action": "repl", "code": "triggerInputModal()", "capture": False})
            assert input_res["repl_result"]["value"] == '"Alice"', input_res
            assert any(m["type"] == "input_box" and m["reply_text"] == "Alice"
                       for m in input_res["modals"]), input_res["modals"]

            assert req({"action": "set_modal_reply", "type": "file_selector", "path": str(game_root / "startup.tjs"), "capture": False})["ok"]
            file_res = req({"action": "repl", "code": "triggerFileModal()", "capture": False})
            assert "startup.tjs" in file_res["repl_result"]["value"], file_res
            assert any(m["type"] == "file_selector" and not m["cancelled"]
                       for m in file_res["modals"]), file_res["modals"]

            # 6. Accessibility tree filtering, metadata, and a11y_action.
            tree_result = req({"action": "a11y_tree", "include_hidden": False, "capture": False})
            nodes = tree_result["accessibility_tree"]["windows"][0]["tree"]["nodes"]
            names = {n["name"] for n in nodes}
            assert "ok_btn" in names
            assert "volume_slider" in names
            assert "invisible_item" not in names
            assert "decorated_item" not in names
            assert "hidden_child" not in names
            btn_node = next(n for n in nodes if n["name"] == "ok_btn")
            assert btn_node["hint"] == "Confirm" and btn_node["focusable"]
            slider_node = next(n for n in nodes if n["name"] == "volume_slider")
            assert slider_node["role"] == "slider" and slider_node["a11yValue"] == "50"

            assert req({"action": "a11y_action", "node_id": "layer:ok_btn", "op": "focus", "capture": False})["ok"]
            assert req({"action": "a11y_action", "node_id": "layer:ok_btn", "op": "click", "capture": False})["ok"]
            assert req({"action": "repl", "code": "buttonClicks", "capture": False})["repl_result"]["value"] == "1"
            assert req({"action": "a11y_action", "node_id": "layer:volume_slider", "op": "increment", "capture": False})["ok"]
            assert req({"action": "repl", "code": "mainWindow.slider.val", "capture": False})["repl_result"]["value"] == "60"

            # 7. Watch expressions & diagnostics.
            w_add = req({"action": "watch", "op": "add", "expr": "currentPage", "capture": False})
            watch_id = w_add["watches"][0]["id"]
            assert w_add["watches"][0]["value"] == "2" and not w_add["watches"][0]["error"]
            w_bad = req({"action": "watch", "op": "add", "expr": "noSuchSymbol()", "capture": False})
            assert w_bad["watches"][1]["error"] and w_bad["watches"][1]["value"].startswith("(error)")
            w_edit = req({"action": "watch", "op": "edit", "watch_id": watch_id, "expr": "currentPage + 10", "capture": False})
            assert w_edit["ok"] and w_edit["watches"][0]["value"] == "12", w_edit
            w_rm = req({"action": "watch", "op": "remove", "watch_id": watch_id, "capture": False})
            assert w_rm["ok"] and len(w_rm["watches"]) == 1, w_rm
            assert req({"action": "watch", "op": "clear", "capture": False})["watches"] == []

            mem = req({"action": "memory_stats", "capture": False})
            assert "self_used_mb" in mem["memory_stats"]
            ev_off = req({"action": "set_event_disabled", "disabled": True, "capture": False})
            assert ev_off["event_disabled"] is True
            ev_on = req({"action": "set_event_disabled", "disabled": False, "capture": False})
            assert ev_on["event_disabled"] is False

            # 8. DAP advanced: conditional breakpoint, multi-frame stackTrace, scopes, variables, evaluate.
            dap.response(dap.send("setBreakpoints", {
                "source": {"name": "startup.tjs",
                           "path": str(game_root / "startup.tjs")},
                "breakpoints": [{"line": inner_calc_line, "condition": "factor > 5"}],
            }))
            # Should NOT stop for factor=2.
            assert req({"action": "repl", "code": "outerCalc(2)", "capture": False})["repl_result"]["value"] == "7"

            # SHOULD stop for factor=10.
            process.stdin.write(json.dumps({
                "id": next_id, "action": "repl", "code": "outerCalc(10)", "capture": False,
            }) + "\n")
            next_id += 1
            process.stdin.flush()
            cond_stop = dap.event("stopped")
            assert cond_stop["body"]["reason"] == "breakpoint"

            stack = dap.response(dap.send("stackTrace", {"threadId": 1}))
            frames = stack["body"]["stackFrames"]
            assert len(frames) >= 2, frames
            assert frames[0]["name"] == "global.innerCalc", frames
            assert frames[1]["name"] == "global.outerCalc", frames

            scopes = dap.response(dap.send("scopes", {"frameId": frames[0]["id"]}))
            scope_map = {s["name"]: s["variablesReference"] for s in scopes["body"]["scopes"]}
            assert {"Locals", "this", "Globals"} <= set(scope_map.keys()), scope_map

            locals_vars = dap.response(dap.send("variables", {"variablesReference": scope_map["Locals"]}))
            local_map = {v["name"]: v for v in locals_vars["body"]["variables"]}
            assert local_map["factor"]["value"] == "10", local_map
            assert local_map["bias"]["value"] == "3", local_map
            nested_ref = local_map["nested"]["variablesReference"]
            assert nested_ref > 0
            nested_vars = dap.response(dap.send("variables", {"variablesReference": nested_ref}))
            nested_map = {v["name"]: v for v in nested_vars["body"]["variables"]}
            items_ref = nested_map["items"]["variablesReference"]
            assert items_ref > 0
            items_vars = dap.response(dap.send("variables", {"variablesReference": items_ref}))
            assert items_vars["body"]["variables"][0]["name"] == "[0]"
            assert items_vars["body"]["variables"][0]["value"] == "10"

            eval_nested = dap.response(dap.send("evaluate", {
                "expression": "nested.items", "frameId": frames[0]["id"],
            }))
            assert eval_nested["body"]["variablesReference"] > 0

            dap.response(dap.send("continue", {"threadId": 1}))
            assert read_jsonline(process.stdout, process)["repl_result"]["value"] == "23"

            # 9. LogPoint emits output event without pausing.
            dap.response(dap.send("setBreakpoints", {
                "source": {"name": "startup.tjs",
                           "path": str(game_root / "startup.tjs")},
                "breakpoints": [{"line": inner_calc_line, "logMessage": "lp={factor}"}],
            }))
            assert req({"action": "repl", "code": "outerCalc(7)", "capture": False})["repl_result"]["value"] == "17"
            out_ev = dap.event("output")
            assert "lp=7" in out_ev["body"]["output"], out_ev

            # Clear breakpoints.
            dap.response(dap.send("setBreakpoints", {
                "source": {"name": "startup.tjs",
                           "path": str(game_root / "startup.tjs")},
                "breakpoints": [],
            }))

            # 10. debugger; statement pauses.
            process.stdin.write(json.dumps({
                "id": next_id, "action": "repl", "code": "triggerDebuggerBreak()", "capture": False,
            }) + "\n")
            next_id += 1
            process.stdin.flush()
            dbg_stop = dap.event("stopped")
            assert dbg_stop["body"]["reason"] == "breakpoint"
            dap.response(dap.send("continue", {"threadId": 1}))
            assert read_jsonline(process.stdout, process)["repl_result"]["value"] == "42"

            # 11. Uncaught exception breakpoint + exceptionInfo.
            dap.response(dap.send("setExceptionBreakpoints", {"filters": ["uncaught"]}))
            process.stdin.write(json.dumps({
                "id": next_id, "action": "repl", "code": "triggerUncaughtThrow()", "capture": False,
            }) + "\n")
            next_id += 1
            process.stdin.flush()
            exc_stop = dap.event("stopped")
            assert exc_stop["body"]["reason"] == "exception"
            exc_info = dap.response(dap.send("exceptionInfo", {"threadId": 1}))
            assert "contract-boom" in exc_info["body"]["description"], exc_info
            dap.response(dap.send("continue", {"threadId": 1}))
            exc_repl = read_jsonline(process.stdout, process)
            assert exc_repl["ok"] is False and exc_repl["error"], exc_repl

            # Disable exception breakpoints and confirm non-fatal event exception handling.
            dap.response(dap.send("setExceptionBreakpoints", {"filters": []}))
            ev_exc = req({"action": "press_key", "key_code": 0x7B, "capture": False})
            assert ev_exc["ok"] is True, ev_exc
            assert any(
                m["type"] == "script_exception"
                and "script exception" in m["message"]
                and "onKeyDown" in m["trace"]
                for m in ev_exc["modals"]
            ), ev_exc["modals"]
            alive = req({"action": "repl", "code": "currentPage", "capture": False})
            assert alive["ok"] is True and alive["repl_result"]["value"] == "2", alive

            check_transition_updates(req)
            quit_result = req({"action": "quit"})
            assert quit_result["ok"] and quit_result["action"] == "quit"
            assert process.wait(timeout=15) == 0
        finally:
            if dap is not None:
                dap.close()
            if process.poll() is None:
                process.terminate()
                process.wait(timeout=15)


if __name__ == "__main__":
    main()
