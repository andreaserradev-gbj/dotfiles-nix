#!/usr/bin/env python3
"""Behavioural tests for config/agy/statusline.py.

Stdlib only, and every case goes through `render()` or `main()` — no test reaches
into a private helper's signature, so the seam is what is pinned. Run with
`python3 -B -m unittest config/agy/test_statusline.py -v`; the `-B` keeps a
`__pycache__` out of the repo, and the same suite runs at Nix build time
(modules/home/agy.nix).
"""

import io
import json
import os
import sys
import tempfile
import time
import unittest
from contextlib import redirect_stdout
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import statusline  # noqa: E402  (path setup must run first)


def strip_ansi(text: str) -> str:
    out = []
    i = 0
    while i < len(text):
        if text[i] == "\033":
            while i < len(text) and text[i] != "m":
                i += 1
            i += 1
            continue
        out.append(text[i])
        i += 1
    return "".join(out)


class TempTree(unittest.TestCase):
    """A throwaway home + brain root, so no case can touch the real $HOME."""

    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)
        self.home = self.root / "home"
        self.brain = self.root / "brain"
        self.home.mkdir()
        self.brain.mkdir()

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def write_transcript(self, path: Path, records: list[dict]) -> Path:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text("\n".join(json.dumps(r) for r in records) + "\n", encoding="utf-8")
        return path

    def model_record(self, model: str, **extra: object) -> dict:
        return {"source": "MODEL", "model": model, **extra}


class ShortenModelTest(unittest.TestCase):
    def test_gemini_forms(self) -> None:
        self.assertEqual(statusline.shorten_model("gemini-3-pro"), "3 Pro")
        self.assertEqual(statusline.shorten_model("gemini-3-flash"), "3 Flash")
        self.assertEqual(statusline.shorten_model("gemini-2.5-pro"), "2.5 Pro")

    def test_dash_version_normalised_to_dot(self) -> None:
        self.assertEqual(statusline.shorten_model("gemini-3-5-pro"), "3.5 Pro")

    def test_agy_suffix_stripped(self) -> None:
        self.assertEqual(statusline.shorten_model("gemini-3-pro-agy"), "3 Pro")
        self.assertEqual(statusline.shorten_model("claude-sonnet-agy"), "sonnet")

    def test_claude_form(self) -> None:
        self.assertEqual(statusline.shorten_model("claude-sonnet-4"), "sonnet-4")

    def test_effort_suffix_mapped(self) -> None:
        self.assertEqual(statusline.shorten_model("gemini-3-pro high"), "3 Pro-H")
        self.assertEqual(statusline.shorten_model("gemini-3-pro minimal"), "3 Pro-Min")
        self.assertEqual(statusline.shorten_model("claude-sonnet-4 low"), "sonnet-4-L")

    def test_empty_input(self) -> None:
        self.assertEqual(statusline.shorten_model("  "), "")


class ClassifyOrchRoleTest(unittest.TestCase):
    def test_exec_step_type_wins(self) -> None:
        self.assertEqual(statusline.classify_orch_role("gemini-3-pro", step_type="EXEC_STEP"), "Exec")

    def test_executor_keyword(self) -> None:
        self.assertEqual(statusline.classify_orch_role("gemini-3-flash"), "Exec")
        self.assertEqual(statusline.classify_orch_role("gpt-mini"), "Exec")

    def test_planner_keyword(self) -> None:
        self.assertEqual(statusline.classify_orch_role("gemini-3-pro"), "Plan")
        self.assertEqual(statusline.classify_orch_role("claude-opus"), "Plan")

    def test_thinking_tie_break(self) -> None:
        # No keyword at all: thinking decides between Plan and the Orch default.
        self.assertEqual(statusline.classify_orch_role("model-x", has_thinking=True), "Plan")
        self.assertEqual(statusline.classify_orch_role("model-x", has_thinking=False), "Orch")

    def test_conflicting_keywords_fall_through(self) -> None:
        self.assertEqual(statusline.classify_orch_role("flash-pro"), "Orch")


class RenderModelTest(TempTree):
    def render(self, data: dict) -> str | None:
        return statusline.render(data, home=self.home, brain_root=self.brain, now=time.time(), env={})

    def orch(self, **extra: object) -> dict:
        """A payload shaped like agy's: an orchestrator wrapper plus its route."""
        payload = {"model": {"display_name": "gemini-3-orchestrator", "id": "orchestrator"}}
        payload.update(extra)
        return payload

    def test_explicit_orchestrator_active_model(self) -> None:
        out = self.render({"orchestrator": {"active_model": "gemini-3-flash"}})
        self.assertEqual(strip_ansi(out), "Exec: 3 Flash")

    def test_explicit_active_model_with_role(self) -> None:
        out = self.render({"active_model": "gemini-3-pro", "orchestrator": {"role": "exec"}})
        self.assertEqual(strip_ansi(out), "Exec: 3 Pro")

    def test_transcript_full_prefers_plain(self) -> None:
        full = self.brain / "conv" / ".system_generated" / "logs" / "transcript_full.jsonl"
        plain = full.with_name("transcript.jsonl")
        self.write_transcript(full, [self.model_record("wrong-model")])
        self.write_transcript(plain, [self.model_record("gemini-3-flash")])
        out = self.render(self.orch(transcript_path=str(full)))
        self.assertEqual(strip_ansi(out), "Exec: 3 Flash")

    def test_conv_id_resolved_inside_injected_brain_root(self) -> None:
        self.write_transcript(
            self.brain / "conv-1" / ".system_generated" / "logs" / "transcript.jsonl",
            [self.model_record("gemini-3-flash")],
        )
        out = statusline.render(
            self.orch(conversation_id="conv-1"),
            home=self.home,
            brain_root=self.brain,
            now=time.time(),
            env={},
        )
        self.assertEqual(strip_ansi(out), "Exec: 3 Flash")

    def test_conv_id_never_probes_the_real_home(self) -> None:
        # A transcript that exists under the INJECTED home but not the injected
        # brain root must not be found: brain_root is authoritative.
        self.write_transcript(
            self.home / ".gemini" / "antigravity-cli" / "brain" / "conv-2" / ".system_generated" / "logs" / "transcript.jsonl",
            [self.model_record("gemini-3-flash")],
        )
        out = statusline.render(
            self.orch(conversation_id="conv-2"),
            home=self.home,
            brain_root=self.brain,
            now=time.time(),
            env={},
        )
        self.assertEqual(strip_ansi(out), "Orch: pending")

    def test_conv_id_uses_env_brain_dir_without_brain_root(self) -> None:
        env_brain = self.root / "envbrain"
        self.write_transcript(
            env_brain / "conv-3" / ".system_generated" / "logs" / "transcript.jsonl",
            [self.model_record("gemini-3-flash")],
        )
        out = statusline.render(
            self.orch(conversation_id="conv-3"),
            home=self.home,
            now=time.time(),
            env={"AGY_BRAIN_DIR": str(env_brain)},
        )
        self.assertEqual(strip_ansi(out), "Exec: 3 Flash")

    def test_newest_brain_fallback(self) -> None:
        old = self.write_transcript(
            self.brain / "old" / ".system_generated" / "logs" / "transcript.jsonl",
            [self.model_record("gemini-3-pro")],
        )
        new = self.write_transcript(
            self.brain / "new" / ".system_generated" / "logs" / "transcript.jsonl",
            [self.model_record("gemini-3-flash")],
        )
        os.utime(old, (1_000_000, 1_000_000))
        now = time.time()
        os.utime(new, (now, now))
        out = statusline.render(self.orch(), home=self.home, brain_root=self.brain, now=now, env={})
        self.assertEqual(strip_ansi(out), "Exec: 3 Flash")

    def test_orch_pending_when_no_transcript(self) -> None:
        out = self.render(self.orch())
        self.assertEqual(strip_ansi(out), "Orch: pending")

    def test_plain_model_renders_shortened_label(self) -> None:
        out = self.render({"model": "gemini-3-pro"})
        self.assertEqual(strip_ansi(out), "3 Pro")

    def test_non_dict_payload_renders_nothing(self) -> None:
        self.assertIsNone(statusline.render(["not", "a", "dict"], home=self.home, env={}))  # type: ignore[arg-type]


class EmptySessionFreshnessTest(TempTree):
    def stage(self, mtime: float) -> None:
        path = self.write_transcript(
            self.brain / "sess" / ".system_generated" / "logs" / "transcript.jsonl",
            [self.model_record("gemini-3-flash")],
        )
        os.utime(path, (mtime, mtime))

    def test_fresh_empty_session_includes_transcript(self) -> None:
        now = 5_000_000.0
        self.stage(now - 5)
        out = statusline.render(
            {"model": "gemini-3-orchestrator", "context_window": {"used_percentage": 0}},
            home=self.home,
            brain_root=self.brain,
            now=now,
            env={},
        )
        self.assertIn("Exec: 3 Flash", strip_ansi(out))

    def test_stale_empty_session_skips_transcript(self) -> None:
        now = 5_000_000.0
        self.stage(now - 60)
        out = statusline.render(
            {"model": "gemini-3-orchestrator", "context_window": {"used_percentage": 0}},
            home=self.home,
            brain_root=self.brain,
            now=now,
            env={},
        )
        self.assertIn("Orch: pending", strip_ansi(out))

    def test_non_empty_session_ignores_cutoff(self) -> None:
        now = 5_000_000.0
        self.stage(now - 3600)
        out = statusline.render(
            {"model": "gemini-3-orchestrator", "context_window": {"used_percentage": 42}},
            home=self.home,
            brain_root=self.brain,
            now=now,
            env={},
        )
        self.assertIn("Exec: 3 Flash", strip_ansi(out))


class TailLastModelTurnTest(TempTree):
    def test_skips_wrapper_and_returns_effective_model(self) -> None:
        path = self.write_transcript(
            self.root / "t.jsonl",
            [
                self.model_record("orchestrator-worker"),
                self.model_record("gemini-3-flash", thinking="pondering"),
            ],
        )
        step_type, model, thinking = statusline.tail_last_model_turn(path)
        self.assertEqual(model, "gemini-3-flash")
        self.assertTrue(thinking)
        self.assertIsNone(step_type)

    def test_corrupt_and_empty_lines_are_skipped(self) -> None:
        path = self.root / "t.jsonl"
        path.write_text(
            "\n".join(
                [
                    json.dumps(self.model_record("gemini-3-pro")),
                    "",
                    "{not json",
                    json.dumps({"source": "USER", "model": "nope"}),
                ]
            )
            + "\n",
            encoding="utf-8",
        )
        # The trailing junk is newer, so the older valid MODEL record must win.
        _, model, _ = statusline.tail_last_model_turn(path)
        self.assertEqual(model, "gemini-3-pro")

    def test_record_straddling_the_first_chunk_boundary_is_found(self) -> None:
        # The first read window is the last 64 KiB. Put the record so that its
        # first bytes sit before that window: the chunk then opens mid-record, its
        # partial leading line must be dropped, and the wider retry must find the
        # record intact.
        target = json.dumps(self.model_record("gemini-3-flash"))
        pad = json.dumps({"source": "TOOL", "blob": "x" * 512})
        path = self.root / "big.jsonl"

        head = ("\n".join([pad] * 600) + "\n").encode()
        tail_len = 65536 - len(target) - 1 + 10  # land the window 10 bytes into it
        filler = (pad + "\n").encode()
        tail = (filler * ((tail_len // len(filler)) + 1))[:tail_len]
        path.write_bytes(head + target.encode() + b"\n" + tail)

        size = path.stat().st_size
        record_start = len(head)
        window_start = size - 65536
        self.assertGreater(size, 262144)
        self.assertLess(record_start, window_start)
        self.assertGreater(record_start + len(target), window_start)

        # The first chunk begins inside the record, so its first line is partial.
        first_line = path.read_bytes()[window_start:].splitlines()[0]
        self.assertNotEqual(first_line, target.encode())

        _, model, _ = statusline.tail_last_model_turn(path)
        self.assertEqual(model, "gemini-3-flash")

    def test_missing_file(self) -> None:
        self.assertEqual(statusline.tail_last_model_turn(self.root / "absent"), (None, None, False))


class FormatContextTest(unittest.TestCase):
    def test_remaining_percentage(self) -> None:
        self.assertIn("ctx 80% left", statusline.format_context({"context_window": {"remaining_percentage": 80}}))

    def test_used_percentage_inverts(self) -> None:
        self.assertIn("ctx 30% left", statusline.format_context({"context_window": {"used_percentage": 70}}))

    def test_current_usage_against_window(self) -> None:
        out = statusline.format_context(
            {
                "context_window": {
                    "context_window_size": 1000,
                    "current_usage": {"input_tokens": 250, "cache_read_input_tokens": 250},
                }
            }
        )
        self.assertIn("ctx 50% left", out)

    def test_clamped_to_range(self) -> None:
        self.assertIn("ctx 100% left", statusline.format_context({"context_window": {"remaining_percentage": 500}}))
        self.assertIn("ctx 0% left", statusline.format_context({"context_window": {"remaining_percentage": -10}}))

    def test_color_thresholds(self) -> None:
        green = statusline.format_context({"context_window": {"remaining_percentage": 90}})
        yellow = statusline.format_context({"context_window": {"remaining_percentage": 30}})
        red = statusline.format_context({"context_window": {"remaining_percentage": 5}})
        self.assertTrue(green.startswith(statusline.GREEN))
        self.assertTrue(yellow.startswith(statusline.YELLOW))
        self.assertTrue(red.startswith(statusline.RED))

    def test_absent_context(self) -> None:
        self.assertIsNone(statusline.format_context({}))


class FormatQuotaTest(unittest.TestCase):
    def test_bucket_ordering(self) -> None:
        out = statusline.format_quota(
            {
                "quota": {
                    "3p-7d": {"remaining_percentage": 90},
                    "weekly": {"remaining_percentage": 80},
                    "5_hour": {"remaining_percentage": 70},
                }
            }
        )
        plain = strip_ansi(out)
        self.assertLess(plain.index("5h"), plain.index("7d"))
        self.assertLess(plain.index("7d"), plain.index("3p-7d"))

    def test_remaining_fraction(self) -> None:
        out = statusline.format_quota({"quota": {"5h": {"remaining_fraction": 0.42}}})
        self.assertIn("5h 42%", strip_ansi(out))

    def test_full_third_party_bucket_suppressed(self) -> None:
        out = statusline.format_quota({"quota": {"3p-5h": {"remaining_percentage": 100}, "5h": {"remaining_percentage": 50}}})
        plain = strip_ansi(out)
        self.assertNotIn("3p-5h", plain)
        self.assertIn("5h 50%", plain)

    def test_reset_suffix_and_duration_forms(self) -> None:
        out = statusline.format_quota({"quota": {"5h": {"remaining_percentage": 50, "reset_in_seconds": 90}}})
        self.assertIn("(1m)", strip_ansi(out))
        self.assertEqual(statusline.format_duration(45), "45s")
        self.assertEqual(statusline.format_duration(3600), "1h")
        self.assertEqual(statusline.format_duration(90000), "1d1h")
        self.assertEqual(statusline.format_duration(400000), "4d")

    def test_absent_quota(self) -> None:
        self.assertIsNone(statusline.format_quota({}))


class MainAdapterTest(unittest.TestCase):
    def run_main(self, stdin_text: str, env: dict[str, str] | None = None) -> tuple[int, str]:
        captured = io.StringIO()
        saved_stdin = sys.stdin
        saved_env = {k: os.environ.get(k) for k in (env or {})}
        try:
            sys.stdin = io.StringIO(stdin_text)
            for key, val in (env or {}).items():
                os.environ[key] = val
            code = 0
            with redirect_stdout(captured):
                try:
                    statusline.main()
                except SystemExit as exc:
                    code = int(exc.code or 0)
            return code, captured.getvalue()
        finally:
            sys.stdin = saved_stdin
            for key, val in saved_env.items():
                if val is None:
                    os.environ.pop(key, None)
                else:
                    os.environ[key] = val

    def test_empty_stdin_prints_nothing(self) -> None:
        code, out = self.run_main("   \n")
        self.assertEqual((code, out), (0, ""))

    def test_malformed_json_exits_zero(self) -> None:
        code, out = self.run_main("{not json")
        self.assertEqual((code, out), (0, ""))

    def test_non_dict_json_prints_nothing(self) -> None:
        code, out = self.run_main("[1, 2, 3]")
        self.assertEqual((code, out), (0, ""))

    def test_dump_captures_raw_stdin(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            dump = Path(tmp) / "payload.json"
            raw = json.dumps({"model": "gemini-3-pro"})
            code, _ = self.run_main(raw, env={"AGY_STATUSLINE_DUMP": str(dump)})
            self.assertEqual(code, 0)
            self.assertEqual(dump.read_text(encoding="utf-8"), raw)

    def test_raised_exception_still_exits_zero(self) -> None:
        original = statusline.render
        statusline.render = lambda *_a, **_k: (_ for _ in ()).throw(RuntimeError("boom"))
        try:
            code, out = self.run_main(json.dumps({"model": "gemini-3-pro"}))
        finally:
            statusline.render = original
        self.assertEqual((code, out), (0, ""))


if __name__ == "__main__":
    unittest.main()
