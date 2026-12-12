#!/usr/bin/env bash
# nup.sh — one-shot system update preview: nfu -> nfb -> git add (update files
# only, no commit) -> nrp -> suggested commit message (printed + copied to
# clipboard). Stops on the first failure so broken updates are never staged or
# built, and leaves unrelated working-tree edits unstaged.
#
# Exit codes: 0 completed through nrp;
#             1 a step or dependency check failed;
#             2 usage error.
set -euo pipefail

usage() {
  cat <<'EOF'
nup — update flake inputs and pinned tools, stage the update files, build a
preview diff without activating or committing, and copy a suggested commit
message to the clipboard.

usage: nup.sh [--help]

Steps run in sequence:
  1. nix flake update            (nfu)
  2. scripts/nfb.sh              (nfb)
  3. git add <update paths>      (flake.lock + paths from `nfb.sh --paths`)
  4. nh os build                 (nrp)
  5. print + copy commit message derived from staged update changes
EOF
}

case "${1:-}" in
  --help | -h)
    usage
    exit 0
    ;;
  "")
    ;;
  *)
    usage >&2
    exit 2
    ;;
esac

missing=""
for c in nix git nh jq; do
  command -v "$c" >/dev/null 2>&1 || missing+=" $c"
done
if [ -n "$missing" ]; then
  printf 'nup: missing dependencies:%s\n' "$missing" >&2
  exit 1
fi

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
nfb_script="$repo_root/scripts/nfb.sh"

[ -x "$nfb_script" ] || {
  printf 'nup: %s not found or not executable\n' "$nfb_script" >&2
  exit 1
}

cd "$repo_root"

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

step() { printf '\n== %s\n' "$1"; }

# build_commit_msg — single-line `Bump ...` subject from staged tool-pin and
# flake.lock diffs against HEAD. Prints nothing when no update file changed.
build_commit_msg() {
  local items=() line joined
  if git show HEAD:modules/home/tool-pins.json >"$tmpdir/old-pins.json" 2>/dev/null &&
    git show :modules/home/tool-pins.json >"$tmpdir/new-pins.json" 2>/dev/null; then
    while IFS= read -r line; do
      [ -n "$line" ] && items+=("$line")
    done < <(jq -rn --slurpfile o "$tmpdir/old-pins.json" --slurpfile n "$tmpdir/new-pins.json" '
      ($o[0]) as $O | ($n[0]) as $N
      | [($O | keys[]), ($N | keys[])] | unique[]
      | select(($O[.].version // "") != ($N[.].version // ""))
      | "\(.) \($N[.].version)"
    ')
  fi
  if git show HEAD:flake.lock >"$tmpdir/old-lock.json" 2>/dev/null &&
    git show :flake.lock >"$tmpdir/new-lock.json" 2>/dev/null; then
    while IFS= read -r line; do
      [ -n "$line" ] && items+=("$line")
    done < <(jq -rn --slurpfile o "$tmpdir/old-lock.json" --slurpfile n "$tmpdir/new-lock.json" '
      ($o[0].nodes) as $O | ($n[0].nodes) as $N
      | [($O | keys[]), ($N | keys[])] | unique[]
      | select(. != "root")
      | select(($O[.].locked.rev // "") != ($N[.].locked.rev // ""))
    ')
  fi
  if [ "${#items[@]}" -gt 0 ]; then
    joined="$(printf '%s, ' "${items[@]}")"
    printf 'Bump %s\n' "${joined%, }"
  elif ! git diff --cached --quiet -- "${paths[@]}" 2>/dev/null; then
    printf 'Bump system\n'
  fi
}

clipboard_note=""
copy_clipboard() {
  local text="$1" b64
  if [ -n "${WAYLAND_DISPLAY:-}" ] && command -v wl-copy >/dev/null 2>&1; then
    if printf '%s' "$text" | wl-copy >/dev/null 2>&1; then
      clipboard_note="copied to clipboard via wl-copy"
      return 0
    fi
  fi
  if command -v pbcopy >/dev/null 2>&1; then
    if printf '%s' "$text" | pbcopy >/dev/null 2>&1; then
      clipboard_note="copied to clipboard via pbcopy"
      return 0
    fi
  fi
  if [ -t 1 ] && command -v base64 >/dev/null 2>&1; then
    b64="$(printf '%s' "$text" | base64 | tr -d '\n')"
    printf '\033]52;c;%s\a' "$b64"
    clipboard_note="copied to clipboard via OSC 52"
    return 0
  fi
  clipboard_note="clipboard unavailable — copy below"
  return 1
}

step "flake update (nfu)"
nix flake update --flake "$repo_root"

step "tool pins (nfb)"
"$nfb_script"

step "stage update files"
managed="$("$nfb_script" --paths)"
paths=(flake.lock)
while IFS= read -r path; do
  [ -n "$path" ] && paths+=("$path")
done <<<"$managed"

git add -- "${paths[@]}"
git status --short

step "build preview (nrp)"
NH_FLAKE="$repo_root" nh os build

commit_msg="$(build_commit_msg)"
if [ -n "$commit_msg" ]; then
  copy_clipboard "$commit_msg" || true
  step "commit message (${clipboard_note})"
  printf '%s\n' "$commit_msg"
else
  step "commit message"
  printf 'nothing changed — nothing to commit\n'
fi
