#!/usr/bin/env bash
# verify.sh — the one static verification gate for this repo: formatting, lint,
# shell tests, the agy status-line suite, the pure-Nix checkers (and their
# negative controls), then host evaluation. CI, the `verify-dotfiles-nix` skill
# and the `nfc` alias all run THIS script, so the gate cannot drift between them.
#
# Every host-evaluation flag is forwarded to check-hosts.sh unchanged; run
# `./scripts/verify.sh --help` for them.
#
# Bash 3.2-safe (macOS): no associative arrays, no `local -n`, no `readarray`.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

usage() {
  cat <<'EOF'
Usage: verify.sh [check-hosts options]
  Runs every static gate, then host evaluation.

  --baseline <ref>           forwarded to check-hosts.sh (default: verified)
  --hosts <h1,h2>            forwarded: evaluate only this validated subset
  --matrix-hosts <h1,h2>     forwarded: restrict the emitted build matrix
  --expect-unchanged <host>  forwarded, repeatable: fail closed unless unchanged
  --matrix-file <path>       forwarded: write the non-unchanged matrix JSON
  --changed-json             stdout carries ONLY the matrix JSON; this script's
                             own output goes to stderr
EOF
}

check_args=()
changed_json=0
while [ $# -gt 0 ]; do
  case "$1" in
    --changed-json)
      changed_json=1
      check_args+=("$1")
      shift
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      check_args+=("$1")
      shift
      ;;
  esac
done

# Human output goes to fd 3: stdout in the ordinary case, stderr when CI asks for
# a pure JSON stdout. One redirect here beats annotating every command below.
if [ "$changed_json" -eq 1 ]; then
  exec 3>&2
else
  exec 3>&1
fi

# Same reasoning as check-hosts.sh: Nix sees only tracked paths, so a green
# result on a tree with untracked files is worse than a red one.
if [ -n "$(git ls-files --others --exclude-standard)" ]; then
  echo "!! WARNING: untracked files — nix will NOT see these:" >&2
  git ls-files --others --exclude-standard | sed 's/^/!!   /' >&2
  echo "!! Run 'git add' before trusting a green result below." >&2
  echo >&2
fi

step() { printf '\n== %s\n' "$1" >&3; }

step "format check"
nix fmt -- --ci >&3

# One devShell startup for every tool-based check: pinned versions on NixOS,
# macOS and an Ubuntu runner alike, and no repeated `nix develop` cost.
step "lint, shell tests and agy status-line suite"
nix develop -c bash -euo pipefail -c '
  statix check .
  deadnix --fail
  shellcheck -x bootstrap.sh scripts/*.sh scripts/pre-commit config/bluetooth/bluetooth-reconnect.sh
  bash scripts/test-scripts.sh
  python3 -B -m unittest config/agy/test_statusline.py -v
' >&3

# Pure-Nix eval gates. Each prints JSON on success and throws on failure; the
# test files are negative controls, so they fail when a checker stops catching
# what it exists to catch.
step "registry check"
nix eval --json --impure --expr 'import ./features/registry-check.nix' >&3

step "registry check self-tests"
nix eval --json --impure --expr 'import ./features/registry-check-test.nix' >&3

step "sops check"
nix eval --json --impure .#nixosConfigurations --apply 'import ./features/sops-check.nix' >&3

step "sops check self-tests"
nix eval --json --impure --expr 'import ./features/sops-check-test.nix' >&3

step "host evaluation"
# check-hosts.sh already routes its own human lines to stderr under
# --changed-json and its JSON to stdout, so its stdout must be left alone here:
# redirecting it to fd 3 would send the JSON into the logs.
if [ "$changed_json" -eq 1 ]; then
  ./scripts/check-hosts.sh ${check_args[@]+"${check_args[@]}"}
else
  ./scripts/check-hosts.sh ${check_args[@]+"${check_args[@]}"} >&3
fi
