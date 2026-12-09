#!/usr/bin/env bash
# test-scripts.sh — PATH-stubbed tests for scripts/check-hosts.sh (nfb.sh cases
# arrive with Sub-PRD 02). `git` and `nix` are stubs in a temp bin dir prepended
# to PATH, so nothing here touches the network, the store, or the real flake:
# every case states its own fixture and asserts on exit code, stdout and the
# emitted matrix. Runs in seconds, anywhere the devShell does.
#
# Usage: test-scripts.sh
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
check_hosts="$repo_root/scripts/check-hosts.sh"

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

stub_bin="$tmpdir/bin"
mkdir -p "$stub_bin"

# --- stubs -------------------------------------------------------------------

cat >"$stub_bin/git" <<'STUB'
#!/usr/bin/env bash
printf 'git %s\n' "$*" >>"$STUB_STATE/log"
case "$1 $2" in
  "ls-files --others")
    [ -n "${STUB_UNTRACKED:-}" ] || exit 0
    case " $* " in
      *" -z "*) printf '%s\0' "$STUB_UNTRACKED" ;;
      *) printf '%s\n' "$STUB_UNTRACKED" ;;
    esac
    ;;
  "remote get-url")
    [ -n "${STUB_REMOTE:-}" ] || {
      echo "fatal: no such remote 'origin'" >&2
      exit 128
    }
    printf '%s\n' "$STUB_REMOTE"
    ;;
  "ls-remote origin")
    [ -n "${STUB_BASELINE_SHA:-}" ] || exit 0
    ref="${3#refs/heads/}"
    [ "$ref" = "${STUB_BASELINE_REF:-verified}" ] || exit 0
    printf '%s\trefs/heads/%s\n' "$STUB_BASELINE_SHA" "$ref"
    ;;
  *)
    echo "stub git: unsupported invocation: $*" >&2
    exit 1
    ;;
esac
STUB

cat >"$stub_bin/nix" <<'STUB'
#!/usr/bin/env bash
printf 'nix %s\n' "$*" >>"$STUB_STATE/log"
case "$*" in
  *--apply*)
    printf '%s' "${STUB_HOSTS:-}"
    exit 0
    ;;
esac
for last; do :; done
attr="${last#*#}"
host="${attr#nixosConfigurations.}"
host="${host%%.*}"
case "$last" in
  github:*)
    # A baseline eval fails exactly like nix does when the attribute is absent
    # on that revision — the state check-hosts.sh must call `unknown`.
    file="$STUB_STATE/base/$host"
    ;;
  .#nixosConfigurations.*)
    file="$STUB_STATE/cur/$host"
    ;;
  *)
    echo "stub nix: unsupported flake reference: $last" >&2
    exit 1
    ;;
esac
if [ ! -f "$file" ]; then
  echo "error: flake does not provide attribute '$attr'" >&2
  exit 1
fi
cat "$file"
STUB
chmod +x "$stub_bin/git" "$stub_bin/nix"
export PATH="$stub_bin:$PATH"

# --- fixture helpers ---------------------------------------------------------

fails=0
pass() { printf 'ok   %s\n' "$1"; }
fail() {
  printf 'FAIL %s\n' "$1"
  fails=$((fails + 1))
}

check_eq() { # label expected actual
  if [ "$2" = "$3" ]; then
    pass "$1"
  else
    fail "$1: expected [$2], got [$3]"
  fi
}

first_line() { # pattern file — 1-based line number of the first match, or blank
  grep -n -m1 -e "$1" "$2" 2>/dev/null | cut -d: -f1 || true
}

# Every case starts from the same green tree: two hosts, both proven unchanged
# against a `verified` ref reachable through a GitHub-style origin.
fixture() {
  fx="$tmpdir/$1"
  mkdir -p "$fx/state/cur" "$fx/state/base"
  : >"$fx/state/log"
  export STUB_STATE="$fx/state"
  export STUB_HOSTS="geekom hplaptop"
  export STUB_UNTRACKED=""
  export STUB_REMOTE="git@github.com:owner/repo.git"
  export STUB_BASELINE_SHA="0123456789abcdef0123456789abcdef01234567"
  export STUB_BASELINE_REF="verified"
  # The slug must come from the remote stub, not a leaked CI environment.
  unset GITHUB_REPOSITORY
}

set_drv() { # host cur|base value
  printf '/nix/store/%s-nixos-system-%s.drv\n' "$3" "$1" >"$fx/state/$2/$1"
}

run_ch() { # args… — sets OUT, ERR, RC
  RC=0
  OUT="$("$check_hosts" "$@" 2>"$fx/err")" || RC=$?
  ERR="$(cat "$fx/err")"
}

# --- case 1: nothing moved ---------------------------------------------------

fixture nothing-moved
set_drv geekom cur aaa
set_drv geekom base aaa
set_drv hplaptop cur bbb
set_drv hplaptop base bbb

run_ch --matrix-file "$fx/matrix.json"
check_eq "nothing moved: exit 0" 0 "$RC"
check_eq "nothing moved: matrix file is []" "[]" "$(cat "$fx/matrix.json")"

run_ch --changed-json
check_eq "nothing moved: --changed-json exit 0" 0 "$RC"
check_eq "nothing moved: stdout carries only the array" "[]" "$OUT"
case "$ERR" in
  *"evaluating geekom"*) pass "--changed-json: progress goes to stderr" ;;
  *) fail "--changed-json: progress missing from stderr" ;;
esac

# --- case 2: one host moved --------------------------------------------------

fixture one-moved
set_drv geekom cur aaa
set_drv geekom base zzz
set_drv hplaptop cur bbb
set_drv hplaptop base bbb

run_ch --matrix-file "$fx/matrix.json"
check_eq "one moved: exit 0" 0 "$RC"
check_eq "one moved: matrix is [geekom]" '["geekom"]' "$(cat "$fx/matrix.json")"

run_ch --expect-unchanged hplaptop
check_eq "one moved: guard on the still host passes" 0 "$RC"

run_ch --expect-unchanged geekom
check_eq "one moved: guard on the mover fails" 1 "$RC"

# --- case 3: baseline eval fails (unknown, not unchanged) --------------------

fixture baseline-missing
set_drv geekom cur aaa
set_drv hplaptop cur bbb
set_drv hplaptop base bbb

run_ch --expect-unchanged geekom --matrix-file "$fx/matrix.json"
check_eq "unknown baseline: guard fails closed" 1 "$RC"
check_eq "unknown baseline: host stays in the matrix" '["geekom"]' "$(cat "$fx/matrix.json")"

# --- case 4: no baseline ref, no origin remote -------------------------------

fixture no-baseline
set_drv geekom cur aaa
set_drv hplaptop cur bbb
STUB_BASELINE_SHA=""
STUB_REMOTE=""

run_ch --changed-json
check_eq "no baseline: exit 0 (correctness-only run)" 0 "$RC"
check_eq "no baseline: every host is a build candidate" '["geekom","hplaptop"]' "$OUT"

run_ch --expect-unchanged geekom
check_eq "no baseline: guard fails closed" 1 "$RC"

# --- case 5: unknown host names ---------------------------------------------

fixture unknown-host
set_drv geekom cur aaa
set_drv hplaptop cur bbb

run_ch --expect-unchanged nope
check_eq "unknown host: --expect-unchanged exits 2" 2 "$RC"
run_ch --hosts nope
check_eq "unknown host: --hosts exits 2" 2 "$RC"
run_ch --matrix-hosts nope
check_eq "unknown host: --matrix-hosts exits 2" 2 "$RC"
run_ch --hosts geekom --expect-unchanged hplaptop
check_eq "excluded host: --expect-unchanged exits 2" 2 "$RC"

# --- case 6: --matrix-hosts filters output, never evaluation -----------------

fixture matrix-filter
set_drv geekom cur aaa
set_drv geekom base zzz
set_drv hplaptop cur bbb
set_drv hplaptop base yyy

run_ch --matrix-hosts geekom --changed-json
check_eq "matrix filter: exit 0" 0 "$RC"
check_eq "matrix filter: only geekom emitted" '["geekom"]' "$OUT"
case "$(cat "$fx/state/log")" in
  *nixosConfigurations.hplaptop.config.system.build.toplevel.drvPath*)
    pass "matrix filter: hplaptop still evaluated" ;;
  *)
    fail "matrix filter: hplaptop was skipped" ;;
esac

# --- case 7: untracked files warn before evaluation -------------------------

fixture untracked
set_drv geekom cur aaa
set_drv geekom base aaa
set_drv hplaptop cur bbb
set_drv hplaptop base bbb
STUB_UNTRACKED="modules/home/new.nix"

RC=0
ALL="$("$check_hosts" 2>&1)" || RC=$?
check_eq "untracked: run still exits 0" 0 "$RC"
printf '%s\n' "$ALL" >"$fx/all"
warn_at="$(first_line 'WARNING: untracked files' "$fx/all")"
eval_at="$(first_line 'evaluating geekom' "$fx/all")"
case "$ALL" in
  *"modules/home/new.nix"*) pass "untracked: offending path named" ;;
  *) fail "untracked: offending path not named" ;;
esac
if [ -n "$warn_at" ] && [ -n "$eval_at" ] && [ "$warn_at" -lt "$eval_at" ]; then
  pass "untracked: warning precedes evaluation"
else
  fail "untracked: warning not before evaluation (warn=$warn_at eval=$eval_at)"
fi

# --- verdict -----------------------------------------------------------------

if [ "$fails" -ne 0 ]; then
  printf '\n%d check(s) failed\n' "$fails" >&2
  exit 1
fi
printf '\nall checks passed\n'
