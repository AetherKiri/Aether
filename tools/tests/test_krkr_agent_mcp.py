import os
from pathlib import Path
import shutil
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from krkr_agent_mcp import (  # noqa: E402
    KrkrAgentSession,
    _build_capture_rect,
    _summarize_response,
    _truncate_list,
)


REPO_ROOT = Path(__file__).resolve().parents[2]
_AGENT_HOST_ENV = os.environ.get("KRKR_AGENT_HOST", "").strip()
AGENT_HOST = (
    Path(_AGENT_HOST_ENV).expanduser().resolve()
    if _AGENT_HOST_ENV
    else REPO_ROOT / "out/krkr-agent/tools/krkr-agent-host"
)
FIXTURE = REPO_ROOT / "tests/fixtures/krkr_agent_kag"


class KrkrAgentMcpHelpersTest(unittest.TestCase):
    def test_truncate_list_keeps_tail(self):
        items, truncated, total = _truncate_list([1, 2, 3, 4, 5], 2)
        self.assertEqual(items, [4, 5])
        self.assertTrue(truncated)
        self.assertEqual(total, 5)

    def test_summarize_response_marks_truncation(self):
        data = {
            "diagnostics": [{"seq": i} for i in range(60)],
            "startup_logs": [f"line {i}" for i in range(100)],
            "modals": [{"type": "script_exception"}],
        }
        out = _summarize_response(data, diagnostics_limit=5, startup_logs_limit=10)
        self.assertEqual(len(out["diagnostics"]), 5)
        self.assertEqual(out["diagnostics"][-1]["seq"], 59)
        self.assertTrue(out["diagnostics_truncated"])
        self.assertEqual(out["diagnostics_total"], 60)
        self.assertEqual(len(out["startup_logs"]), 10)
        self.assertTrue(out["startup_logs_truncated"])
        self.assertEqual(out["startup_logs_total"], 100)
        self.assertEqual(out["modals"], [{"type": "script_exception"}])

    def test_build_capture_rect_requires_all_four_fields(self):
        self.assertIsNone(_build_capture_rect(None, None, None, None))
        with self.assertRaises(ValueError):
            _build_capture_rect(0, 0, 100, None)
        self.assertEqual(
            _build_capture_rect(1, 2, 30, 40),
            {"x": 1, "y": 2, "width": 30, "height": 40},
        )


@unittest.skipUnless(AGENT_HOST.is_file() and FIXTURE.is_dir(), "krkr-agent-host not built")
class KrkrAgentMcpIntegrationTest(unittest.TestCase):
    def test_session_end_to_end_with_dap_and_startup_failure(self):
        with tempfile.TemporaryDirectory(prefix="krkr-mcp-test-") as temp:
            temp_path = Path(temp)
            game_root = temp_path / "game"
            shutil.copytree(FIXTURE, game_root)
            startup_lines = (game_root / "startup.tjs").read_text(encoding="utf-8").splitlines()
            bp_line = next(
                idx for idx, line in enumerate(startup_lines, 1)
                if "INNER_CALC_BP" in line
            )

            session = KrkrAgentSession(default_executable=str(AGENT_HOST), default_timeout=20.0)
            try:
                ready = session.open(
                    str(game_root),
                    enable_repl=True,
                    enable_dap=True,
                    startup_timeout=30.0,
                )
                self.assertTrue(ready["ok"])
                self.assertIsInstance(ready["dap_port"], int)
                self.assertGreater(ready["dap_port"], 0)

                obs = session.action({"action": "observe", "capture": True})
                self.assertTrue(obs["observation"]["captured"])
                self.assertTrue(Path(obs["observation"]["image_path"]).is_file())

                repl = session.action({"action": "repl", "code": "outerCalc(2)", "capture": False})
                self.assertEqual(repl["repl_result"]["value"], "7")

                bp = session.dap_breakpoints(
                    "set_line",
                    source_path=str(game_root / "startup.tjs"),
                    breakpoints=[{"line": bp_line, "condition": "factor > 5"}],
                )
                self.assertTrue(bp["body"]["breakpoints"][0]["verified"])

                paused = session.action({"action": "repl", "code": "outerCalc(10)", "capture": False})
                self.assertTrue(paused["paused"])
                self.assertEqual(paused["stopped_event"]["body"]["reason"], "breakpoint")

                with self.assertRaises(RuntimeError):
                    session.action({"action": "observe", "capture": False})

                stack = session.dap_inspect("stack_trace", thread_id=1)
                frames = stack["body"]["stackFrames"]
                self.assertEqual(frames[0]["name"], "global.innerCalc")

                ev = session.dap_inspect("evaluate", expression="factor", frame_id=frames[0]["id"])
                self.assertEqual(ev["body"]["result"], "10")

                resumed = session.dap_control("continue", thread_id=1)
                self.assertFalse(resumed.get("paused", False))
                self.assertEqual(resumed["repl_result"]["value"], "23")

                session.close()

                # Startup failure surfaces stderr instead of opaque EOF.
                broken_dir = temp_path / "broken"
                broken_dir.mkdir()
                (broken_dir / "startup.tjs").write_text(
                    "throw new Exception('mcp-startup-boom');\n", encoding="utf-8"
                )
                with self.assertRaises(RuntimeError) as ctx:
                    session.open(str(broken_dir), startup_timeout=20.0)
                self.assertIn("mcp-startup-boom", str(ctx.exception))
                logs = session.logs(lines=40)
                self.assertTrue(any("mcp-startup-boom" in line for line in logs["stderr_lines"]))
            finally:
                session.close()


if __name__ == "__main__":
    unittest.main()
