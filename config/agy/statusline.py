#!/usr/bin/env python3
"""Compact status line renderer for Google Antigravity CLI (`agy`)."""

import json
import os
import re
import sys
from pathlib import Path

RESET = "\033[0m"
DIM = "\033[2m"
CYAN = "\033[36m"
GREEN = "\033[32m"
YELLOW = "\033[33m"
RED = "\033[31m"
SEP = f"{DIM} │ {RESET}"

EFFORT_MAP = {"high": "H", "medium": "M", "low": "L", "minimal": "Min"}


def color_pct(pct: float, green_min: float, yellow_min: float) -> str:
    if pct >= green_min:
        return GREEN
    if pct >= yellow_min:
        return YELLOW
    return RED


def shorten_model(name: str) -> str:
    s = name.strip()
    if not s:
        return s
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


def resolve_transcript_path(data: dict) -> Path | None:
    tp = data.get("transcript_path")
    if isinstance(tp, str) and tp.strip():
        return Path(os.path.expanduser(tp.strip()))
    conv_id = data.get("conversation_id") or data.get("session_id")
    if isinstance(conv_id, str) and conv_id.strip():
        return (
            Path.home()
            / ".gemini"
            / "antigravity-cli"
            / "brain"
            / conv_id.strip()
            / ".system_generated"
            / "logs"
            / "transcript.jsonl"
        )
    return None


def tail_last_model_turn(path: Path) -> tuple[str | None, str | None, bool]:
    """Return (step_type, model_id, exited_plan) for the latest MODEL entry."""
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
                model_id = obj.get("model")
                if obj.get("source") == "MODEL" and isinstance(model_id, str) and model_id:
                    tcs = obj.get("tool_calls") or []
                    exited = any(
                        isinstance(tc, dict) and tc.get("name") == "exit_plan_mode"
                        for tc in tcs
                    )
                    step_type = obj.get("type")
                    return (step_type if isinstance(step_type, str) else None, model_id, exited)
            if read_len >= size:
                break
    return (None, None, False)


def format_model(data: dict) -> str | None:
    raw_model = data.get("model")
    model_name = ""
    model_id = ""
    if isinstance(raw_model, dict):
        model_name = str(raw_model.get("display_name") or "")
        model_id = str(raw_model.get("id") or "")
        effort = str(raw_model.get("effort") or "")
        if effort and effort.lower() not in f"{model_name} {model_id}".lower():
            model_name = f"{model_name or model_id} ({effort})"
    elif isinstance(raw_model, str):
        model_name = raw_model
        model_id = raw_model

    orch = data.get("orchestrator") if isinstance(data.get("orchestrator"), dict) else {}
    explicit_active = data.get("active_model") or orch.get("active_model") or orch.get("model")
    explicit_role = str(orch.get("role") or orch.get("phase") or "").lower()

    tx_path = resolve_transcript_path(data)
    step_type, tx_model, exited_plan = tail_last_model_turn(tx_path) if tx_path else (None, None, False)

    is_orch = bool(
        orch
        or explicit_active
        or "orchestrator" in f"{model_name} {model_id}".lower()
        or (tx_model and model_id and shorten_model(tx_model).lower() != shorten_model(model_id).lower())
    )

    if explicit_active:
        role = "Exec" if "exec" in explicit_role else "Plan" if "plan" in explicit_role else "Orch"
        return f"{CYAN}{role}: {shorten_model(str(explicit_active))}{RESET}"

    if is_orch:
        if tx_model:
            upper_type = (step_type or "").upper()
            if "EXEC" in upper_type or (
                exited_plan and data.get("agent_state") in ("working", "busy", "tool_use")
            ):
                role = "Exec"
            elif "PLAN" in upper_type:
                role = "Plan"
            else:
                role = "Orch"
            return f"{CYAN}{role}: {shorten_model(tx_model)}{RESET}"
        return f"{DIM}Orch: pending{RESET}"

    label = model_name or model_id
    return f"{CYAN}{shorten_model(label)}{RESET}" if label else None


def _num(val: object) -> float | None:
    if isinstance(val, (int, float)) and not isinstance(val, bool):
        return float(val)
    return None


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

    def sort_key(item: tuple[str, object]) -> tuple[int, str]:
        label = short_bucket(item[0])
        rank = 0 if label.endswith("5h") else 1 if label.endswith("7d") else 2
        return (rank, label)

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
        reset_s = _num(info.get("reset_in_seconds"))
        suffix = f" ({format_duration(reset_s)})" if pct < 100 and reset_s and reset_s > 0 else ""
        parts.append(f"{color_pct(rem, 50, 20)}{short_bucket(bucket)} {pct}%{suffix}{RESET}")

    return f"{DIM} · {RESET}".join(parts) if parts else None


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
        if not isinstance(data, dict):
            return
        parts = [p for fn in (format_model, format_context, format_quota) if (p := fn(data))]
        if parts:
            print(SEP.join(parts))
    except Exception:
        sys.exit(0)


if __name__ == "__main__":
    main()
