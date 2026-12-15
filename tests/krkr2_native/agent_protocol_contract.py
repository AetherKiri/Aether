import json
import os
import select
import shutil
import socket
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

    def response(self, request_seq):
        deadline = time.monotonic() + 15
        while time.monotonic() < deadline:
            message = self.read()
            if (message.get("type") == "response" and
                    message.get("request_seq") == request_seq):
                if not message.get("success", False):
                    raise AssertionError(message)
                return message
        raise TimeoutError(f"no DAP response for request {request_seq}")

    def event(self, name):
        deadline = time.monotonic() + 15
        while time.monotonic() < deadline:
            message = self.read()
            if message.get("type") == "event" and message.get("event") == name:
                return message
        raise TimeoutError(f"no DAP {name} event")


def read_jsonline(stream, process, timeout=30):
    ready, _, _ = select.select([stream], [], [], timeout)
    if not ready:
        raise TimeoutError("Agent host did not write a JSONL response")
    line = stream.readline()
    if not line:
        raise RuntimeError(f"Agent host exited with {process.poll()}")
    return json.loads(line)


def main():
    executable = Path(sys.argv[1]).resolve()
    fixture = Path(sys.argv[2]).resolve()
    breakpoint_line = next(
        index for index, line in enumerate(
            (fixture / "startup.tjs").read_text(encoding="utf-8").splitlines(), 1)
        if "global.advanceKAGPage();" in line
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
        try:
            ready = read_jsonline(process.stdout, process)
            assert ready["type"] == "ready" and ready["ok"]
            dap = DapClient(ready["dap_port"])

            initialize = dap.send("initialize", {"adapterID": "aether-krkr"})
            dap.response(initialize)
            dap.event("initialized")
            attach = dap.send("attach", {"program": str(game_root)})
            dap.response(attach)
            set_breakpoints = dap.send("setBreakpoints", {
                "source": {"name": "startup.tjs",
                           "path": str(game_root / "startup.tjs")},
                "breakpoints": [{"line": breakpoint_line}],
            })
            breakpoint_result = dap.response(set_breakpoints)
            assert breakpoint_result["body"]["breakpoints"][0]["verified"]
            configured = dap.send("configurationDone")
            dap.response(configured)

            process.stdin.write(json.dumps({
                "id": 1, "action": "click", "x": 640, "y": 360,
            }) + "\n")
            process.stdin.flush()
            stopped = dap.event("stopped")
            assert stopped["body"]["reason"] == "breakpoint"

            evaluate = dap.send("evaluate", {
                "expression": "currentPage", "context": "watch",
            })
            evaluated = dap.response(evaluate)
            assert evaluated["body"]["result"] == "1"

            resume = dap.send("continue", {"threadId": 1})
            dap.response(resume)
            click_result = read_jsonline(process.stdout, process)
            assert click_result["id"] == 1 and click_result["ok"]

            process.stdin.write(json.dumps({
                "id": 2, "action": "repl", "code": "currentPage",
            }) + "\n")
            process.stdin.flush()
            repl_result = read_jsonline(process.stdout, process)
            assert repl_result["repl_result"]["value"] == "2"

            process.stdin.write(json.dumps({
                "id": 3, "action": "a11y_tree",
            }) + "\n")
            process.stdin.flush()
            tree_result = read_jsonline(process.stdout, process)
            windows = tree_result["accessibility_tree"]["windows"]
            assert windows and windows[0]["tree"]["root"], tree_result

            process.stdin.write('{"id":4,"action":"quit"}\n')
            process.stdin.flush()
            quit_result = read_jsonline(process.stdout, process)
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
