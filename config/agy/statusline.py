#!/usr/bin/env python3
"""Compact status line renderer for Google Antigravity CLI (`agy`).

`render()` is the whole behaviour: given the hook's JSON payload plus the
outside world it depends on (home directory, brain root, clock, environment), it
returns the line `agy` should show, or None. `main()` is only the CLI adapter
that feeds it stdin — so every rule below is testable without a real `$HOME`, a
real clock, or an `agy` process (config/agy/test_statusline.py).
"""

import json
import os
import re
import sys
import time
from collections.abc import Mapping
from pathlib import Path

RESET = "\033[0m"
DIM = "\033[2m"
CYAN = "\033[36m"
GREEN = "\033[32m"
YELLOW = "\033[33m"
RED = "\033[31m"
SEP = f"{DIM} │ {RESET}"

EFFORT_MAP = {"high": "H", "medium": "M", "low": "L", "minimal": "Min"}
EXECUTOR_KEYWORDS = {"hydrogen", "flash", "lite", "fast", "mini", "haiku", "nano", "worker"}
PLANNER_KEYWORDS = {"carbon", "argon", "neon", "pro", "opus", "sonnet", "thinking", "reason"}

PRODUCTS = ("antigravity-cli", "antigravity", "antigravity-ide")


def color_pct(pct: float, green_min: float, yellow_min: float) -> str:
    if pct >= green_min:
        return GREEN
    if pct >= yellow_min:
        return YELLOW
    return RED


def is_orchestrator_wrapper(name: str) -> bool:
    low = name.lower()
    return "orchestrator" in low and "-worker" not in low


def classify_orch_role(model: str, has_thinking: bool = False, step_type: str | None = None) -> str:
    if step_type and "EXEC" in step_type.upper():
        return "Exec"
    toks = re.findall(r"[a-z0-9]+", model.lower())
    is_exec = any(t in EXECUTOR_KEYWORDS for t in toks)
    is_plan = any(t in PLANNER_KEYWORDS for t in toks)
    if is_exec and not is_plan:
        return "Exec"
    if is_plan and not is_exec:
        return "Plan"
    if has_thinking:
        return "Plan"
    return "Orch"


def shorten_model(name: str) -> str:
    s = name.strip()
    if not s:
        return s
    s = re.sub(r"-agy$", "", s, flags=re.IGNORECASE)
    s = re.sub(r"(^|-)(\d+)-(\d+)(?=-|$)", r"\1\2.\3", s)
    tokens = re.split(r"[\s\-()]+", s)
    tokens = [t for t in tokens if t]
    if not tokens:
        return s

    effort = ""
    if tokens[-1].lower() in EFFORT_MAP:
        effort = EFFORT_MAP[tokens.pop().lower()]

    if tokens and tokens[0].lower() == "gemini":
        rest = tokens[1:]
        if rest and re.fullmatch(r"\d+(?:\.\d+)?", rest[0]):
            ver = rest[0]
            rest = rest[1:]
        else:
            ver = ""
        if rest:
            label = " ".join(w.capitalize() for w in rest)
            if rest[0].lower() in ("flash", "pro") and ver:
                label = f"{ver} {label}"
            return f"{label}-{effort}" if effort else label

    if tokens[0].lower() == "claude" and len(tokens) > 1:
        base = "-".join(tokens[1:])
        return f"{base}-{effort}" if effort else base

    return f"{' '.join(tokens)}-{effort}" if effort else s


def _num(val: object) -> float | None:
    if isinstance(val, (int, float)) and not isinstance(val, bool):
        return float(val)
    return None


def _expand_user(raw: str, home: Path) -> Path:
    """Expand a leading `~` against the INJECTED home, never the process's.

    os.path.expanduser reads $HOME from the real environment, which would make
    every "hermetic" transcript lookup silently depend on the machine it runs on.
    A named `~user` has no injected meaning, so it still goes through expanduser.
    """
    if raw == "~":
        return home
    if raw.startswith("~/"):
        return home / raw[2:]
    if raw.startswith("~"):
        return Path(os.path.expanduser(raw))
    return Path(raw)


def _brain_root(home: Path, env: Mapping[str, str]) -> Path:
    raw = env.get("AGY_BRAIN_DIR")
    if raw:
        return _expand_user(raw, home)
    return home / ".gemini" / "antigravity-cli" / "brain"


def resolve_transcript_candidates(
    data: dict,
    *,
    home: Path,
    brain_root: Path | None = None,
    now: float,
    env: Mapping[str, str],
) -> list[Path]:
    candidates: list[Path] = []
    seen: set[Path] = set()

    def push(path: Path) -> None:
        if path not in seen:
            seen.add(path)
            candidates.append(path)

    tp = data.get("transcript_path") or data.get("transcriptPath")
    if isinstance(tp, str) and tp.strip():
        p = _expand_user(tp.strip(), home)
        if p.name.lower() == "transcript_full.jsonl":
            push(p.with_name("transcript.jsonl"))
        push(p)

    conv_id = (
        data.get("conversation_id")
        or data.get("session_id")
        or data.get("conversationId")
        or data.get("sessionId")
    )
    if isinstance(conv_id, str) and conv_id.strip():
        sub = Path(conv_id.strip()) / ".system_generated" / "logs" / "transcript.jsonl"
        # An injected brain_root is authoritative: looking under $HOME as well
        # would let a caller's explicit root be overridden by the machine's own
        # state, which is exactly what the render() seam exists to prevent.
        if brain_root is not None:
            push(brain_root / sub)
        else:
            env_brain = env.get("AGY_BRAIN_DIR")
            if env_brain:
                push(_expand_user(env_brain, home) / sub)
            else:
                for product in PRODUCTS:
                    push(home / ".gemini" / product / "brain" / sub)

    if any(c.is_file() for c in candidates):
        return candidates

    # When agy omits transcript_path/conversation_id from statusLine stdin, pick the
    # newest brain transcript unless the context is brand-new and the file is stale.
    cw = data.get("context_window") if isinstance(data.get("context_window"), dict) else {}
    used_pct = _num(cw.get("used_percentage"))
    rem_pct = _num(cw.get("remaining_percentage"))
    tot_in = _num(cw.get("total_input_tokens"))
    is_empty_session = (used_pct == 0) or (rem_pct == 100 and (tot_in is None or tot_in == 0))

    root = brain_root if brain_root is not None else _brain_root(home, env)
    if root.is_dir():
        newest: tuple[float, Path] | None = None
        try:
            for entry in root.iterdir():
                if not entry.is_dir():
                    continue
                t_path = entry / ".system_generated" / "logs" / "transcript.jsonl"
                try:
                    mtime = t_path.stat().st_mtime
                except OSError:
                    continue
                if newest is None or mtime > newest[0]:
                    newest = (mtime, t_path)
        except OSError:
            newest = None

        if newest is not None:
            mtime, t_path = newest
            if not is_empty_session or (now - mtime <= 15):
                push(t_path)

    return candidates


def tail_last_model_turn(path: Path) -> tuple[str | None, str | None, bool]:
    """Return (step_type, model_id, has_thinking) for the latest non-wrapper MODEL entry."""
    if not path.is_file():
        return (None, None, False)
    size = path.stat().st_size
    if size == 0:
        return (None, None, False)

    # Read from EOF in bounded chunks so long sessions stay within the 5s hook budget.
    with path.open("rb") as fh:
        for chunk_size in (65536, 262144, 1048576):
            read_len = min(size, chunk_size)
            fh.seek(size - read_len)
            chunk = fh.read(read_len)
            lines = chunk.splitlines()
            if read_len < size and lines:
                lines = lines[1:]
            for raw_line in reversed(lines):
                if not raw_line.strip():
                    continue
                try:
                    obj = json.loads(raw_line)
                except ValueError:
                    continue
                if not isinstance(obj, dict):
                    continue
                if obj.get("source") != "MODEL" and obj.get("type") != "PLANNER_RESPONSE":
                    continue
                model_id = obj.get("model")
                if not isinstance(model_id, str) or not model_id.strip():
                    continue
                if is_orchestrator_wrapper(model_id):
                    continue
                thinking = obj.get("thinking")
                has_thinking = bool(isinstance(thinking, str) and thinking.strip())
                step_type = obj.get("type")
                return (step_type if isinstance(step_type, str) else None, model_id.strip(), has_thinking)
            if read_len >= size:
                break
    return (None, None, False)


def format_model(
    data: dict,
    *,
    home: Path,
    brain_root: Path | None,
    now: float,
    env: Mapping[str, str],
) -> str | None:
    raw_model = data.get("model")
    model_name = ""
    model_id = ""
    raw_dict = raw_model if isinstance(raw_model, dict) else {}
    if raw_dict:
        model_name = str(raw_dict.get("display_name") or "")
        model_id = str(raw_dict.get("id") or "")
        effort = str(raw_dict.get("effort") or "")
        if effort and effort.lower() not in f"{model_name} {model_id}".lower():
            model_name = f"{model_name or model_id} ({effort})"
    elif isinstance(raw_model, str):
        model_name = raw_model
        model_id = raw_model

    orch = data.get("orchestrator") if isinstance(data.get("orchestrator"), dict) else {}
    explicit_role = str(orch.get("role") or orch.get("phase") or "").lower()
    explicit_active = ""
    for cand in (
        raw_dict.get("active_model"),
        raw_dict.get("routed_model"),
        raw_dict.get("actual_model"),
        raw_dict.get("sub_model"),
        data.get("active_model"),
        data.get("routed_model"),
        data.get("routing_model"),
        orch.get("active_model"),
        orch.get("model"),
    ):
        if isinstance(cand, str) and cand.strip() and not is_orchestrator_wrapper(cand):
            explicit_active = cand.strip()
            break

    step_type: str | None = None
    tx_model: str | None = None
    has_thinking = False
    for tx_path in resolve_transcript_candidates(data, home=home, brain_root=brain_root, now=now, env=env):
        step_type, tx_model, has_thinking = tail_last_model_turn(tx_path)
        if tx_model:
            break

    is_orch = bool(
        orch
        or explicit_active
        or is_orchestrator_wrapper(f"{model_name} {model_id}")
        or (tx_model and model_id and shorten_model(tx_model).lower() != shorten_model(model_id).lower())
    )

    if explicit_active:
        if "exec" in explicit_role:
            role = "Exec"
        elif "plan" in explicit_role:
            role = "Plan"
        else:
            role = classify_orch_role(explicit_active)
        return f"{CYAN}{role}: {shorten_model(explicit_active)}{RESET}"

    if is_orch:
        if tx_model:
            role = classify_orch_role(tx_model, has_thinking=has_thinking, step_type=step_type)
            return f"{CYAN}{role}: {shorten_model(tx_model)}{RESET}"
        return f"{DIM}Orch: pending{RESET}"

    label = model_name or model_id
    return f"{CYAN}{shorten_model(label)}{RESET}" if label else None


def format_context(data: dict) -> str | None:
    cw = data.get("context_window")
    if not isinstance(cw, dict):
        return None
    rem = _num(cw.get("remaining_percentage"))
    if rem is None:
        used = _num(cw.get("used_percentage"))
        if used is not None:
            rem = 100.0 - used
    if rem is None:
        size = _num(cw.get("context_window_size"))
        cu = cw.get("current_usage")
        if size and size > 0 and isinstance(cu, dict):
            tokens = sum(_num(cu.get(k)) or 0.0 for k in (
                "input_tokens",
                "cache_read_input_tokens",
                "cache_creation_input_tokens",
            ))
            rem = 100.0 * (1.0 - tokens / size)
    if rem is None:
        return None
    rem = max(0.0, min(100.0, rem))
    return f"{color_pct(rem, 40, 20)}ctx {round(rem)}% left{RESET}"


def format_duration(seconds: float) -> str:
    sec = max(0, int(seconds))
    if sec >= 86400:
        d, rem = divmod(sec, 86400)
        h = rem // 3600
        return f"{d}d{h}h" if d < 3 and h > 0 else f"{d}d"
    if sec >= 3600:
        h, rem = divmod(sec, 3600)
        m = rem // 60
        return f"{h}h{m}m" if m > 0 else f"{h}h"
    if sec >= 60:
        return f"{sec // 60}m"
    return f"{sec}s"


def short_bucket(name: str) -> str:
    low = name.lower()
    prefix = "3p-" if "3p" in low else ""
    if "5h" in low or "5_hour" in low:
        return f"{prefix}5h"
    if "weekly" in low or "7d" in low:
        return f"{prefix}7d"
    for p in ("gemini-", "gemini_"):
        if low.startswith(p):
            return name[len(p):]
    return name


def format_quota(data: dict) -> str | None:
    quota = data.get("quota")
    if not isinstance(quota, dict) or not quota:
        return None

    rank_map = {"5h": 0, "7d": 1, "3p-5h": 2, "3p-7d": 3}

    def sort_key(item: tuple[str, object]) -> tuple[int, str]:
        label = short_bucket(item[0])
        return (rank_map.get(label, 4), label)

    parts = []
    for bucket, info in sorted(quota.items(), key=sort_key):
        if not isinstance(info, dict):
            continue
        frac = _num(info.get("remaining_fraction"))
        rem = frac * 100.0 if frac is not None else _num(info.get("remaining_percentage"))
        if rem is None:
            continue
        rem = max(0.0, min(100.0, rem))
        pct = round(rem)
        label = short_bucket(bucket)
        if label.startswith("3p-") and pct >= 100:
            continue
        reset_s = _num(info.get("reset_in_seconds"))
        suffix = f" ({format_duration(reset_s)})" if pct < 100 and reset_s and reset_s > 0 else ""
        parts.append(f"{color_pct(rem, 50, 20)}{label} {pct}%{suffix}{RESET}")

    return f"{DIM} · {RESET}".join(parts) if parts else None


def render(
    data: dict,
    *,
    home: Path | None = None,
    brain_root: Path | None = None,
    now: float | None = None,
    env: Mapping[str, str] | None = None,
) -> str | None:
    """The status line for one hook payload, or None when there is nothing to show.

    Every outside dependency is a parameter: pass them in and the result depends
    on nothing else (that is what config/agy/test_statusline.py asserts). Omitted
    ones fall back to this process's home, clock and environment, which is what
    the installed script wants.
    """
    if not isinstance(data, dict):
        return None
    home = Path.home() if home is None else home
    now = time.time() if now is None else now
    env = os.environ if env is None else env

    parts = [
        p
        for fn in (
            lambda: format_model(data, home=home, brain_root=brain_root, now=now, env=env),
            lambda: format_context(data),
            lambda: format_quota(data),
        )
        if (p := fn())
    ]
    return SEP.join(parts) if parts else None


def main() -> None:
    try:
        raw = sys.stdin.read()
        if dump := os.environ.get("AGY_STATUSLINE_DUMP"):
            try:
                Path(dump).write_text(raw, encoding="utf-8")
            except OSError:
                pass
        if not raw.strip():
            return
        data = json.loads(raw)
        out = render(data)
        if out:
            print(out)
    except Exception:
        # A status line must never break the hook it is attached to.
        sys.exit(0)


if __name__ == "__main__":
    main()
