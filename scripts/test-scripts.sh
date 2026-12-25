#!/usr/bin/env bash
# test-scripts.sh — PATH-stubbed tests for scripts/check-hosts.sh, scripts/nfb.sh,
# scripts/nup.sh and scripts/verify.sh. `git` and `nix` are stubs in a temp bin dir prepended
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

# --- case 3b: a CURRENT-tree eval failure withholds the matrix file ----------
#
# The matrix is CI's build list, and it is written only when every evaluation
# succeeded. A tree that fails to evaluate must never hand CI a partial list it
# would build as if complete — so the file must not exist at all.

fixture eval-fails
set_drv geekom base aaa
set_drv hplaptop cur bbb
set_drv hplaptop base bbb
# No `state/cur/geekom`: the stub nix answers a current-tree eval with the same
# error real nix prints for a broken configuration.
printf 'pre-existing\n' >"$fx/matrix.json"

run_ch --matrix-file "$fx/matrix.json"
check_eq "eval failure: exit 1" 1 "$RC"
check_eq "eval failure: matrix file not overwritten" "pre-existing" "$(cat "$fx/matrix.json")"
case "$ERR" in
  *"geekom: EVAL FAILED"*) pass "eval failure: host named" ;;
  *) fail "eval failure: EVAL FAILED not reported" ;;
esac

rm -f "$fx/matrix.json"
run_ch --matrix-file "$fx/matrix.json"
check_eq "eval failure: matrix file not created" 1 "$RC"
if [ -e "$fx/matrix.json" ]; then
  fail "eval failure: matrix file was created"
else
  pass "eval failure: no matrix file created"
fi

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

# --- nfb.sh fixture group ----------------------------------------------------
#
# Each case gets its own copy of the repo pieces nfb.sh touches, its own stub bin
# dir, and its own release fixtures. Prompts are driven through a real pty, so
# nfb.sh needs no test-only branch: `[ -t 0 ]` is decided by the kernel.

nfb_bin="$tmpdir/nfb-bin"
mkdir -p "$nfb_bin"

cat >"$nfb_bin/uname" <<'STUB'
#!/usr/bin/env bash
if [ "${1:-}" = -m ]; then
  printf '%s\n' "${STUB_ARCH:-x86_64}"
  exit 0
fi
exec /bin/uname "$@"
STUB

cat >"$nfb_bin/git" <<'STUB'
#!/usr/bin/env bash
case "$1 ${2:-}" in
  "status --short") exit 0 ;;
  *) echo "stub git: unsupported invocation: $*" >&2; exit 1 ;;
esac
STUB

# nix: only the two subcommands nfb.sh uses. Hashes are synthetic but stable, so
# a fixture can state the exact SRI it expects.
cat >"$nfb_bin/nix" <<'STUB'
#!/usr/bin/env bash
for last; do :; done
case "$*" in
  "hash convert --hash-algo sha256 --from base16 --to sri "*)
    printf 'sha256-%s-sri\n' "$last"
    ;;
  "hash convert --hash-algo sha512 --from base16 --to sri "*)
    printf 'sha512-%s-sri\n' "$last"
    ;;
  "store prefetch-file --json --hash-type sha"* )
    printf '%s\n' "$last" >>"$STUB_NFB/prefetch.log"
    f="$STUB_NFB/prefetch/$(basename "$last")"
    if [ ! -f "$f" ]; then
      echo "error: unable to download '${last}': stub has no such asset" >&2
      exit 1
    fi
    printf '{"hash":"%s"}\n' "$(cat "$f")"
    ;;
  *)
    echo "stub nix: unsupported invocation: $*" >&2
    exit 1
    ;;
esac
STUB

# wget: the release sources are file lookups, so each case states its own
# upstream reality by writing (or omitting) the file.
cat >"$nfb_bin/wget" <<'STUB'
#!/usr/bin/env bash
out=""
url=""
while [ $# -gt 0 ]; do
  case "$1" in
    -qO) out="$2"; shift 2 ;;
    -qO-) shift ;;
    --timeout=* | --tries=*) shift ;;
    -*) shift ;;
    *)
      url="$1"
      shift
      ;;
  esac
done
case "$url" in
  https://releases.herdr.dev/core/latest.json) f="$STUB_NFB/manifest-core.json" ;;
  https://releases.herdr.dev/app/latest.json) f="$STUB_NFB/manifest-app.json" ;;
  https://api.github.com/repos/ChmaraX/herdr-nvim/releases/latest) f="$STUB_NFB/gh-herdr-nvim.json" ;;
  https://api.github.com/repos/can1357/oh-my-pi/releases/latest) f="$STUB_NFB/gh-omp.json" ;;
  https://api.github.com/repos/herdrdev/herdr/releases/latest) f="$STUB_NFB/gh-herdr.json" ;;
  https://api.github.com/repos/qu8n/mddog/releases/latest) f="$STUB_NFB/gh-mddog.json" ;;
  https://raw.githubusercontent.com/herdrdev/herdr/*) f="$STUB_NFB/asset.ts" ;;
  https://storage.googleapis.com/antigravity-public/antigravity-cli/latest) f="$STUB_NFB/agy-cli-latest" ;;
  https://storage.googleapis.com/antigravity-public/antigravity-cli/*/manifest.json) f="$STUB_NFB/agy-cli-manifest.json" ;;
  https://antigravity-hub-auto-updater-974169037036.us-central1.run.app/manifest/latest-x64-linux.yml) f="$STUB_NFB/agy-hub.yml" ;;
  https://antigravity-ide-auto-updater-974169037036.us-central1.run.app/api/update/linux-x64/stable/latest) f="$STUB_NFB/agy-ide.json" ;;
  *)
    echo "wget: cannot resolve ${url}" >&2
    exit 8
    ;;
esac
if [ ! -f "$f" ]; then
  echo "wget: 404 for ${url}" >&2
  exit 8
fi
if [ -n "$out" ]; then cat "$f" >"$out"; else cat "$f"; fi
STUB
chmod +x "$nfb_bin/uname" "$nfb_bin/git" "$nfb_bin/nix" "$nfb_bin/wget"

# pty_run.py REPLY CMD… — run CMD with stdin on a pty (so `[ -t 0 ]` is true),
# answering every prompt with REPLY. Output of both streams is merged, because a
# pty child has no separate stderr to merge for us.
cat >"$tmpdir/pty_run.py" <<'PY'
import os
import pty
import subprocess
import sys

reply = (sys.argv[1] + "\n").encode()
master, slave = pty.openpty()
proc = subprocess.Popen(sys.argv[2:], stdin=slave,
                        stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
os.close(slave)
# Canonical mode buffers these; the child consumes one line per prompt.
os.write(master, reply * 16)
out = proc.communicate()[0]
os.close(master)
sys.stdout.buffer.write(out)
sys.exit(proc.returncode)
PY

# file_sha PATH — sha256 without assuming sha256sum (absent on macOS).
if command -v sha256sum >/dev/null 2>&1; then
  file_sha() { sha256sum "$1" | cut -d' ' -f1; }
else
  file_sha() { shasum -a 256 "$1" | cut -d' ' -f1; }
fi

# nfb_fixture NAME [ARCH] — a private checkout plus an empty release fixture dir.
nfb_fixture() {
  fx="$tmpdir/nfb-$1"
  mkdir -p "$fx/repo/scripts" "$fx/repo/modules/home" "$fx/repo/config/omp"
  mkdir -p "$fx/nfb/prefetch"
  cp "$repo_root/scripts/nfb.sh" "$fx/repo/scripts/nfb.sh"
  cp "$repo_root/modules/home/tool-pins.json" "$fx/repo/modules/home/tool-pins.json"
  # Pin deterministic starting versions in the fixture copy so real tool-pins.json
  # bumps (via nfb/nup) do not break these tests while keeping the live schema.
  pin_set herdr-core version 0.1.23
  pin_set herdr-app version 0.1.21
  pin_set herdr-nvim version 1.4.0
  pin_set omp version 19.4.9
  pin_set herdr version 0.9.5
  pin_set mddog version 1.16.0
  pin_set antigravity-cli version 1.6.0
  pin_set antigravity-hub version 2.40.0
  pin_set antigravity-ide version 2.10.0
  pin_set antigravity-ide vscodeVersion 1.107.0
  printf '{"tag_name":"v1.4.0","assets":[{"name":"herdr-nvim-app-x86_64-unknown-linux-gnu.tar.gz","digest":"sha256:ff00"}]}\n' >"$fx/nfb/gh-herdr-nvim.json"
  printf '{"tag_name":"v1.16.0","assets":[{"name":"mdd-linux-x86_64.tar.gz","digest":"sha256:ee00"}]}\n' >"$fx/nfb/gh-mddog.json"
  printf '1.6.0\n' >"$fx/nfb/agy-cli-latest"
  printf '{"platforms":{"linux-x64":{"url":"https://storage.googleapis.com/antigravity-public/antigravity-cli/1.6.0-111/linux-x64/cli_linux_x64.tar.gz","sha512":"aa11"}}}\n' >"$fx/nfb/agy-cli-manifest.json"
  printf 'version: 2.40.0\nfiles:\n  - url: https://storage.googleapis.com/antigravity-public/antigravity-hub/2.40.0-222/linux-x64/Antigravity.AppImage\n' >"$fx/nfb/agy-hub.yml"
  printf '{"url":"https://edgedl.me.gvt1.com/edgedl/release2/j0qc3/antigravity/stable/2.10.0-333/linux-x64/Antigravity IDE.tar.gz","sha256hash":"cc33","productVersion":"1.107.0"}\n' >"$fx/nfb/agy-ide.json"
  cp "$repo_root/config/omp/herdr-omp-agent-state.ts" \
    "$fx/repo/config/omp/herdr-omp-agent-state.ts"
  : >"$fx/nfb/prefetch.log"
  printf '// HERDR_INTEGRATION_ID=omp\n// HERDR_INTEGRATION_VERSION=11\n' >"$fx/nfb/asset.ts"
  export STUB_NFB="$fx/nfb"
  export STUB_ARCH="${2:-x86_64}"
}

pin_set() { # TOOL KEY VALUE
  local tmp
  tmp="$(mktemp "$tmpdir/pin.XXXXXX")"
  jq --indent 2 --arg t "$1" --arg k "$2" --arg v "$3" '.[$t][$k] = $v' \
    "$fx/repo/modules/home/tool-pins.json" >"$tmp"
  mv "$tmp" "$fx/repo/modules/home/tool-pins.json"
}

pin_get() { # TOOL KEY
  jq -r --arg t "$1" --arg k "$2" '.[$t][$k] // empty' \
    "$fx/repo/modules/home/tool-pins.json"
}

pin_hash() { # TOOL — the x86_64-linux hash (a key jq can only reach quoted)
  jq -r --arg t "$1" '.[$t]["x86_64-linux"] // empty' \
    "$fx/repo/modules/home/tool-pins.json"
}

pin_sha() { file_sha "$fx/repo/modules/home/tool-pins.json"; }
asset_sha() { file_sha "$fx/repo/config/omp/herdr-omp-agent-state.ts"; }
prefetch_count() { wc -l <"$fx/nfb/prefetch.log" | tr -d ' '; }

# The hash the stub nix reports for a downloaded asset.
stub_download() { # ASSET_NAME SRI
  printf '%s\n' "$2" >"$STUB_NFB/prefetch/$1"
}

run_nfb() { # non-interactive: stdin from /dev/null
  RC=0
  OUT="$(cd "$fx/repo" && PATH="$nfb_bin:$PATH" bash scripts/nfb.sh 2>"$fx/err" </dev/null)" || RC=$?
  ERR="$(cat "$fx/err")"
}

run_nfb_tty() { # REPLY — interactive; both streams arrive merged in OUT
  RC=0
  OUT="$(cd "$fx/repo" && PATH="$nfb_bin:$PATH" python3 -B "$tmpdir/pty_run.py" "$1" \
    bash scripts/nfb.sh)" || RC=$?
  ERR="$OUT"
}

# Release fixtures. Each case overwrites only what it needs to differ.
gh_omp() { # TAG [DIGEST]
  if [ -n "${2:-}" ]; then
    printf '{"tag_name":"%s","assets":[{"name":"omp-linux-x64","digest":"%s"}]}\n' "$1" "$2" >"$STUB_NFB/gh-omp.json"
  else
    printf '{"tag_name":"%s","assets":[{"name":"omp-linux-x64"}]}\n' "$1" >"$STUB_NFB/gh-omp.json"
  fi
}
gh_herdr() { # TAG [DIGEST]
  if [ -n "${2:-}" ]; then
    printf '{"tag_name":"%s","assets":[{"name":"herdr-linux-x86_64","digest":"%s"}]}\n' "$1" "$2" >"$STUB_NFB/gh-herdr.json"
  else
    printf '{"tag_name":"%s","assets":[{"name":"herdr-linux-x86_64"}]}\n' "$1" >"$STUB_NFB/gh-herdr.json"
  fi
}
manifest_core() { # VERSION SHA256_HEX
  printf '{"version":"%s","targets":{"linux-x86_64":{"url":"https://releases.herdr.dev/core/%s/herdr-core-linux-x86_64.tar.gz","sha256":"%s"}}}\n' \
    "$1" "$1" "$2" >"$STUB_NFB/manifest-core.json"
}
manifest_app() { # VERSION SHA256_HEX [CORE_MIN]
  if [ -n "${3:-}" ]; then
    printf '{"version":"%s","core_min":"%s","targets":{"linux-x86_64":{"url":"https://releases.herdr.dev/app/%s/herdr-app-linux-x86_64.tar.gz","sha256":"%s"}}}\n' \
      "$1" "$3" "$1" "$2" >"$STUB_NFB/manifest-app.json"
  else
    printf '{"version":"%s","targets":{"linux-x86_64":{"url":"https://releases.herdr.dev/app/%s/herdr-app-linux-x86_64.tar.gz","sha256":"%s"}}}\n' \
      "$1" "$1" "$2" >"$STUB_NFB/manifest-app.json"
  fi
}

# --- case 1: non-TTY reports and writes nothing ------------------------------

nfb_fixture non-tty
manifest_core 0.2.0 aa01
manifest_app 0.2.0 bb01 0.1.11
gh_omp v20.0.0 sha256:cc01
gh_herdr v0.10.0 sha256:dd01
before_pins="$(pin_sha)"
before_asset="$(asset_sha)"
run_nfb
check_eq "nfb non-TTY: exit 0" 0 "$RC"
check_eq "nfb non-TTY: pin file untouched" "$before_pins" "$(pin_sha)"
check_eq "nfb non-TTY: vendored asset untouched" "$before_asset" "$(asset_sha)"
case "$OUT" in
  *"herdr-core: 0.1.23 -> 0.2.0 available (not applied: no TTY)"*)
    pass "nfb non-TTY: reports the core bump"
    ;;
  *) fail "nfb non-TTY: core bump not reported" ;;
esac
check_eq "nfb non-TTY: no prefetch without a prompt" 0 "$(prefetch_count)"

# --- case 2: herdr-app core_min refusal -------------------------------------

nfb_fixture core-min
manifest_core 0.0.1 aa02
manifest_app 0.2.0 bb02 0.1.11
gh_omp v19.4.9 sha256:cc02
gh_herdr v0.9.5 sha256:dd02
# The pinned core is older than the app's core_min; the core itself is current,
# so only the app offers a bump — and it must be refused.
pin_set herdr-core version 0.0.1
# No app asset staged: the core_min guard must refuse before any download, so
# reaching the fetch would be a different failure than the one under test.
before_pins="$(pin_sha)"
run_nfb_tty y
check_eq "nfb core_min: exit 1" 1 "$RC"
check_eq "nfb core_min: pin file untouched" "$before_pins" "$(pin_sha)"
check_eq "nfb core_min: nothing downloaded" 0 "$(prefetch_count)"
case "$OUT" in
  *"needs herdr-core >= 0.1.11"*) pass "nfb core_min: refusal names the constraint" ;;
  *) fail "nfb core_min: refusal message missing" ;;
esac

# --- case 3: published digest disagrees with the bytes ----------------------

nfb_fixture hash-mismatch
manifest_core 0.1.23 aa03
manifest_app 0.1.21 bb03 0.1.11
gh_omp v20.0.0 sha256:cc03
gh_herdr v0.9.5 sha256:dd03
stub_download omp-linux-x64 sha256-somethingelse-sri
before_pins="$(pin_sha)"
run_nfb_tty y
check_eq "nfb hash mismatch: exit 1" 1 "$RC"
check_eq "nfb hash mismatch: pin file untouched" "$before_pins" "$(pin_sha)"
case "$OUT" in
  *"digest sha256-cc03-sri != downloaded sha256-somethingelse-sri"*)
    pass "nfb hash mismatch: names both hashes"
    ;;
  *) fail "nfb hash mismatch: message missing" ;;
esac

# --- case 4: aarch64-darwin skips the cross-check ---------------------------

nfb_fixture darwin arm64
manifest_core 0.1.23 aa04
manifest_app 0.1.21 bb04 0.1.11
gh_omp v20.0.0 sha256:cc04
gh_herdr v0.9.5 sha256:dd04
run_nfb_tty y
check_eq "nfb darwin: exit 0" 0 "$RC"
check_eq "nfb darwin: writes the pin" "20.0.0" "$(pin_get omp version)"
check_eq "nfb darwin: records the published digest" "sha256-cc04-sri" "$(pin_hash omp)"
check_eq "nfb darwin: skips every prefetch" 0 "$(prefetch_count)"
case "$OUT" in
  *"arm64 — asset digests will not be cross-checked"*) pass "nfb darwin: notices the skipped check" ;;
  *) fail "nfb darwin: notice missing" ;;
esac

# --- case 5: no published digest prefetches exactly once --------------------

nfb_fixture no-digest
manifest_core 0.1.23 aa05
manifest_app 0.1.21 bb05 0.1.11
gh_omp v20.0.0
gh_herdr v0.9.5 sha256:dd05
stub_download omp-linux-x64 sha256-prefetched05-sri
run_nfb_tty y
check_eq "nfb no digest: exit 0" 0 "$RC"
check_eq "nfb no digest: prefetched exactly once" 1 "$(prefetch_count)"
check_eq "nfb no digest: pin records the fetched hash" \
  "sha256-prefetched05-sri" "$(pin_hash omp)"

# --- case 6: vendored-asset guard failure aborts before any write -----------

nfb_fixture guard-fail
manifest_core 0.1.23 aa06
manifest_app 0.1.21 bb06 0.1.11
gh_omp v19.4.9 sha256:cc06
gh_herdr v0.10.0 sha256:dd06
stub_download herdr-linux-x86_64 sha256-dd06-sri
printf '// some other file entirely\n' >"$STUB_NFB/asset.ts"
before_pins="$(pin_sha)"
before_asset="$(asset_sha)"
run_nfb_tty y
check_eq "nfb guard fail: exit 1" 1 "$RC"
check_eq "nfb guard fail: pin file untouched" "$before_pins" "$(pin_sha)"
check_eq "nfb guard fail: vendored asset untouched" "$before_asset" "$(asset_sha)"
case "$OUT" in
  *"does not match guard"*) pass "nfb guard fail: guard named" ;;
  *) fail "nfb guard fail: guard message missing" ;;
esac

# --- case 7: a full successful bump of all pinned tools ---------------------

nfb_fixture success
manifest_core 0.2.0 aa07
# No core_min in this manifest: the key must be REMOVED, not left stale.
manifest_app 0.2.0 bb07
printf '{"tag_name":"v1.5.0","assets":[{"name":"herdr-nvim-app-x86_64-unknown-linux-gnu.tar.gz","digest":"sha256:ff07"}]}\n' >"$STUB_NFB/gh-herdr-nvim.json"
gh_omp v20.0.0 sha256:cc07
gh_herdr v0.10.0 sha256:dd07
printf '{"tag_name":"v1.17.0","assets":[{"name":"mdd-linux-x86_64.tar.gz","digest":"sha256:ee07"}]}\n' >"$STUB_NFB/gh-mddog.json"
printf '1.6.5\n' >"$STUB_NFB/agy-cli-latest"
printf '{"platforms":{"linux-x64":{"url":"https://storage.googleapis.com/antigravity-public/antigravity-cli/1.6.5-444/linux-x64/cli_linux_x64.tar.gz","sha512":"aa44"}}}\n' >"$STUB_NFB/agy-cli-manifest.json"
printf 'version: 2.43.1\nfiles:\n  - url: https://storage.googleapis.com/antigravity-public/antigravity-hub/2.43.1-555/linux-x64/Antigravity.AppImage\n' >"$STUB_NFB/agy-hub.yml"
printf '{"url":"https://edgedl.me.gvt1.com/edgedl/release2/j0qc3/antigravity/stable/2.11.0-666/linux-x64/Antigravity IDE.tar.gz","sha256hash":"cc66","productVersion":"1.108.0"}\n' >"$STUB_NFB/agy-ide.json"
stub_download herdr-core-linux-x86_64.tar.gz sha256-aa07-sri
stub_download herdr-app-linux-x86_64.tar.gz sha256-bb07-sri
stub_download herdr-nvim-app-x86_64-unknown-linux-gnu.tar.gz sha256-ff07-sri
stub_download omp-linux-x64 sha256-cc07-sri
stub_download herdr-linux-x86_64 sha256-dd07-sri
stub_download mdd-linux-x86_64.tar.gz sha256-ee07-sri
stub_download cli_linux_x64.tar.gz sha512-aa44-sri
stub_download Antigravity.tar.gz sha256-hub555-sri
stub_download Antigravity%20IDE.tar.gz sha256-cc66-sri
run_nfb_tty y
check_eq "nfb success: exit 0" 0 "$RC"
check_eq "nfb success: core version" "0.2.0" "$(pin_get herdr-core version)"
check_eq "nfb success: core url" \
  "https://releases.herdr.dev/core/0.2.0/herdr-core-linux-x86_64.tar.gz" \
  "$(pin_get herdr-core url)"
check_eq "nfb success: core hash" "sha256-aa07-sri" "$(pin_hash herdr-core)"
check_eq "nfb success: app version" "0.2.0" "$(pin_get herdr-app version)"
check_eq "nfb success: app core_min removed" "" "$(pin_get herdr-app core_min)"
check_eq "nfb success: herdr-nvim url" \
  "https://github.com/ChmaraX/herdr-nvim/releases/download/v1.5.0/herdr-nvim-app-x86_64-unknown-linux-gnu.tar.gz" \
  "$(pin_get herdr-nvim url)"
check_eq "nfb success: herdr-nvim hash" "sha256-ff07-sri" "$(pin_hash herdr-nvim)"
check_eq "nfb success: omp url" \
  "https://github.com/can1357/oh-my-pi/releases/download/v20.0.0/omp-linux-x64" \
  "$(pin_get omp url)"
check_eq "nfb success: omp hash" "sha256-cc07-sri" "$(pin_hash omp)"
check_eq "nfb success: herdr url" \
  "https://github.com/herdrdev/herdr/releases/download/v0.10.0/herdr-linux-x86_64" \
  "$(pin_get herdr url)"
check_eq "nfb success: mddog url" \
  "https://github.com/qu8n/mddog/releases/download/v1.17.0/mdd-linux-x86_64.tar.gz" \
  "$(pin_get mddog url)"
check_eq "nfb success: mddog hash" "sha256-ee07-sri" "$(pin_hash mddog)"
check_eq "nfb success: antigravity-cli version" "1.6.5" "$(pin_get antigravity-cli version)"
check_eq "nfb success: antigravity-cli hash" "sha512-aa44-sri" "$(pin_hash antigravity-cli)"
check_eq "nfb success: antigravity-hub version" "2.43.1" "$(pin_get antigravity-hub version)"
check_eq "nfb success: antigravity-hub url" \
  "https://storage.googleapis.com/antigravity-public/antigravity-hub/2.43.1-555/linux-x64/Antigravity.tar.gz" \
  "$(pin_get antigravity-hub url)"
check_eq "nfb success: antigravity-hub hash" "sha256-hub555-sri" "$(pin_hash antigravity-hub)"
check_eq "nfb success: antigravity-ide version" "2.11.0" "$(pin_get antigravity-ide version)"
check_eq "nfb success: antigravity-ide url encoded" \
  "https://edgedl.me.gvt1.com/edgedl/release2/j0qc3/antigravity/stable/2.11.0-666/linux-x64/Antigravity%20IDE.tar.gz" \
  "$(pin_get antigravity-ide url)"
check_eq "nfb success: antigravity-ide hash" "sha256-cc66-sri" "$(pin_hash antigravity-ide)"
check_eq "nfb success: antigravity-ide vscodeVersion" "1.108.0" "$(pin_get antigravity-ide vscodeVersion)"
check_eq "nfb success: vendored asset re-vendored" \
  "// HERDR_INTEGRATION_VERSION=11" \
  "$(grep -m1 '^// HERDR_INTEGRATION_VERSION=' "$fx/repo/config/omp/herdr-omp-agent-state.ts")"
case "$OUT" in
  *"re-vendored"*) pass "nfb success: marker change reported" ;;
  *) fail "nfb success: marker change not reported" ;;
esac
case "$OUT" in
  *"npx skills add herdrdev/herdr"*) pass "nfb success: npx reminder kept" ;;
  *) fail "nfb success: npx reminder missing" ;;
esac

# --- case 8: --paths prints managed paths without touching the network -------

nfb_fixture paths
RC=0
OUT="$(cd "$fx/repo" && PATH="$nfb_bin:$PATH" bash scripts/nfb.sh --paths 2>"$fx/err")" || RC=$?
check_eq "nfb --paths: exit 0" 0 "$RC"
check_eq "nfb --paths: prints pin file and vendored asset" \
  $'modules/home/tool-pins.json\nconfig/omp/herdr-omp-agent-state.ts' "$OUT"
check_eq "nfb --paths: no prefetch" 0 "$(prefetch_count)"

# --- verify.sh ------------------------------------------------------------------
#
# verify.sh is the entrypoint CI and nfc share, so its own contract needs a test:
# flag forwarding, gate order, the --changed-json stdout discipline, and the rule
# that a failing gate stops the run before any matrix file appears.
#
# The `nix` stub answers by SHAPE and records every argv, so the assertions read
# the recorded command lines — including the whole script passed to
# `nix develop -c …`, which is where the inner gates live. No tool stub is needed
# for those: verify.sh hands them to nix as one string.

verify_bin="$tmpdir/verify-bin"
mkdir -p "$verify_bin"

cat >"$verify_bin/nix" <<'STUB'
#!/usr/bin/env bash
printf 'nix %s\n' "$*" >>"$STUB_VERIFY/log"
case "$*" in
  fmt\ --\ --ci)
    exit 0
    ;;
  develop\ -c\ *)
    if [ -n "${STUB_VERIFY_DEVFAIL:-}" ]; then
      echo "stub: a devShell gate failed" >&2
      exit 1
    fi
    exit 0
    ;;
esac
# Host discovery: `eval --raw .#nixosConfigurations --apply …`.
for a in "$@"; do
  [ "$a" = "--raw" ] && raw=1
done
case "$*" in
  *--raw*--apply*|*--apply*--raw*)
    # Host discovery: `eval --raw .#nixosConfigurations --apply '<concat>'`.
    # The SOPS gate also evaluates .#nixosConfigurations with --apply, but never
    # asks for --raw, so this arm must not swallow it.
    printf '%s' "${STUB_HOSTS:-}"
    exit 0
    ;;
esac
# Pure-Nix checkers: any other --expr / --apply evaluation.
case "$*" in
  *--expr*|*--apply*)
    if [ -n "${STUB_VERIFY_EVALFAIL_MATCH:-}" ]; then
      case "$*" in
        *"$STUB_VERIFY_EVALFAIL_MATCH"*) echo "stub: checker threw" >&2; exit 1 ;;
      esac
    fi
    printf '{"ok":true}\n'
    exit 0
    ;;
esac
for last; do :; done
attr="${last#*#}"
host="${attr#nixosConfigurations.}"
host="${host%%.*}"
case "$last" in
  github:*) f="$STUB_STATE/base/$host" ;;
  .#nixosConfigurations.*) f="$STUB_STATE/cur/$host" ;;
  *) echo "stub nix: unexpected arg '$last'" >&2; exit 1 ;;
esac
[ -f "$f" ] || {
  echo "error: flake does not provide attribute '$attr'" >&2
  exit 1
}
cat "$f"
STUB
chmod +x "$verify_bin/nix"
# verify.sh's own preflight, and check-hosts.sh, both shell out to `git`.
ln -sf "$stub_bin/git" "$verify_bin/git"

verify_fixture() {
  fx="$tmpdir/verify-$1"
  mkdir -p "$fx/state/cur" "$fx/state/base"
  : >"$fx/state/log"
  : >"$fx/log"
  export STUB_STATE="$fx/state"
  export STUB_VERIFY="$fx"
  export STUB_HOSTS="geekom hplaptop"
  export STUB_UNTRACKED=""
  export STUB_REMOTE="git@github.com:owner/repo.git"
  export STUB_BASELINE_SHA="0123456789abcdef0123456789abcdef01234567"
  export STUB_BASELINE_REF="verified"
  unset STUB_VERIFY_DEVFAIL STUB_VERIFY_EVALFAIL_MATCH
  export PATH="$verify_bin:$PATH"
}

verify_set_drv() { # host cur|base value
  printf '/nix/store/%s-nixos-system-%s.drv\n' "$3" "$1" >"$fx/state/$2/$1"
}

run_verify() { # args… — sets RC, VOUT (stdout), VERR (stderr)
  RC=0
  VOUT="$(cd "$repo_root" && ./scripts/verify.sh "$@" 2>"$fx/err")" || RC=$?
  VERR="$(cat "$fx/err")"
}

# --- case v1: every host flag reaches check-hosts.sh ------------------------
#
# Nothing logs check-hosts.sh's own argv, so each flag is proven by its EFFECT:
# a narrowed evaluation, a different baseline ref on the wire, a narrowed
# matrix, a guard verdict, and a file at the requested path. A current-tree
# evaluation is `eval --raw .#…`; the baseline fetch is the `github:` form.

verify_fixture forwards
verify_set_drv geekom cur aaa
verify_set_drv geekom base aaa
verify_set_drv hplaptop cur bbb
verify_set_drv hplaptop base yyy
export STUB_BASELINE_REF=otherref

run_verify --baseline otherref --hosts geekom --matrix-hosts geekom \
  --expect-unchanged geekom --matrix-file "$fx/matrix.json"
check_eq "verify: exit 0" 0 "$RC"
check_eq "verify: unchanged host keeps the matrix empty" '[]' "$(cat "$fx/matrix.json")"
check_eq "verify: --matrix-file written where asked" 1 \
  "$([ -f "$fx/matrix.json" ] && echo 1 || echo 0)"
# Without --changed-json the human report belongs on STDOUT: that is what a human
# and CI read, and stderr must stay reserved for warnings.
case "$VOUT" in
  *"== format check"*) pass "verify: report goes to stdout by default" ;;
  *) fail "verify: report not on stdout" ;;
esac
check_eq "verify: --baseline reached the baseline fetch" 1 \
  "$(grep -c 'ls-remote origin refs/heads/otherref' "$fx/state/log")"
check_eq "verify: --hosts evaluated geekom" 1 \
  "$(grep -c -- 'eval --raw .#nixosConfigurations\.geekom\.config' "$fx/log")"
check_eq "verify: --hosts skipped hplaptop" 0 \
  "$(grep -c -- 'eval --raw .#nixosConfigurations\.hplaptop\.config' "$fx/log")"

# --expect-unchanged is fail-closed: the same guarded host as a mover fails.
verify_set_drv geekom base zzz
: >"$fx/log"
run_verify --expect-unchanged geekom
check_eq "verify: --expect-unchanged fails on a mover" 1 "$RC"

# --matrix-hosts narrows the emitted matrix while both hosts are evaluated.
: >"$fx/log"
run_verify --matrix-hosts geekom,hplaptop --changed-json
check_eq "verify: both movers reach the matrix" '["geekom","hplaptop"]' "$VOUT"
: >"$fx/log"
run_verify --matrix-hosts hplaptop --changed-json
check_eq "verify: --matrix-hosts narrows the matrix" '["hplaptop"]' "$VOUT"
check_eq "verify: --matrix-hosts still evaluates the other host" 1 \
  "$(grep -c -- 'eval --raw .#nixosConfigurations\.geekom\.config' "$fx/log")"

# --- case v2: the gate list is complete and ordered ------------------------

for needle in \
  "nix fmt -- --ci" \
  "statix check ." \
  "deadnix --fail" \
  "shellcheck -x" \
  "scripts/test-scripts.sh" \
  "test_statusline.py" \
  "registry-check.nix" \
  "registry-check-test.nix" \
  "sops-check.nix" \
  "sops-check-test.nix"; do
  case "$(cat "$fx/log")" in
    *"$needle"*) pass "verify: $needle ran" ;;
    *) fail "verify: $needle missing" ;;
  esac
done
fmt_at="$(first_line 'nix fmt' "$fx/log")"
eval_at="$(first_line 'registry-check.nix' "$fx/log")"
host_at="$(first_line 'nixosConfigurations' "$fx/log")"
if [ -n "$fmt_at" ] && [ -n "$eval_at" ] && [ -n "$host_at" ] &&
  [ "$fmt_at" -lt "$eval_at" ] && [ "$eval_at" -lt "$host_at" ]; then
  pass "verify: format -> checkers -> host evaluation order"
else
  fail "verify: gate order wrong (fmt=$fmt_at eval=$eval_at host=$host_at)"
fi

# --- case v3: a failing devShell gate stops the run ------------------------

verify_fixture devfail
verify_set_drv geekom cur aaa
verify_set_drv geekom base aaa
verify_set_drv hplaptop cur bbb
verify_set_drv hplaptop base bbb
export STUB_VERIFY_DEVFAIL=1
run_verify --matrix-file "$fx/matrix.json"
check_eq "verify devfail: exit non-zero" 1 "$RC"
if [ -e "$fx/matrix.json" ]; then
  fail "verify devfail: matrix written despite failure"
else
  pass "verify devfail: no matrix file"
fi
check_eq "verify devfail: host evaluation never ran" 0 "$(grep -c 'nixosConfigurations\.\(geekom\|hplaptop\)\.config' "$fx/log" || true)"

# --- case v4: a failing checker stops the run ------------------------------

verify_fixture evalfail
verify_set_drv geekom cur aaa
verify_set_drv geekom base aaa
verify_set_drv hplaptop cur bbb
verify_set_drv hplaptop base bbb
export STUB_VERIFY_EVALFAIL_MATCH=sops-check.nix
run_verify --matrix-file "$fx/matrix.json"
check_eq "verify evalfail: exit non-zero" 1 "$RC"
if [ -e "$fx/matrix.json" ]; then
  fail "verify evalfail: matrix written despite failure"
else
  pass "verify evalfail: no matrix file"
fi
check_eq "verify evalfail: self-test evaluated before the failing gate" 1 \
  "$(grep -c 'registry-check-test.nix' "$fx/log")"

# --- case v5: --changed-json keeps stdout pure -----------------------------

verify_fixture changedjson
verify_set_drv geekom cur aaa
verify_set_drv geekom base zzz
verify_set_drv hplaptop cur bbb
verify_set_drv hplaptop base bbb
run_verify --changed-json --matrix-hosts geekom,hplaptop
check_eq "verify --changed-json: exit 0" 0 "$RC"
check_eq "verify --changed-json: stdout is the bare array" '["geekom"]' "$VOUT"
case "$VERR" in
  *"== format check"*) pass "verify --changed-json: step banners went to stderr" ;;
  *) fail "verify --changed-json: step banners missing from stderr" ;;
esac
case "$VERR" in
  *"== registry check"*) pass "verify --changed-json: checker output went to stderr" ;;
  *) fail "verify --changed-json: checker output missing from stderr" ;;
esac
case "$VOUT" in
  *"== "*|*'{"ok":true}'*|*"unchanged vs"*) fail "verify --changed-json: stdout contaminated" ;;
  *) pass "verify --changed-json: stdout carries only the array" ;;
esac

# --- case v6: untracked files warn before anything runs --------------------

verify_fixture untracked
verify_set_drv geekom cur aaa
verify_set_drv geekom base aaa
verify_set_drv hplaptop cur bbb
verify_set_drv hplaptop base bbb
STUB_UNTRACKED="features/new.nix"
RC=0
VOUT="$(cd "$repo_root" && ./scripts/verify.sh 2>"$fx/err")" || RC=$?
VERR="$(cat "$fx/err")"
check_eq "verify untracked: exit 0" 0 "$RC"
case "$VERR" in
  *"WARNING: untracked files"*) pass "verify untracked: warning printed" ;;
  *) fail "verify untracked: warning missing" ;;
esac
case "$VERR" in
  *"features/new.nix"*) pass "verify untracked: path named" ;;
  *) fail "verify untracked: path not named" ;;
esac
# The warning goes to stderr and the step banner to stdout, so ordering is only
# meaningful over the merged stream — which is also what a human or CI sees.
{ cat "$fx/err"; printf '%s\n' "$VOUT"; } >"$fx/merged"
warn_at="$(first_line 'WARNING: untracked files' "$fx/merged")"
fmt_at="$(first_line '== format check' "$fx/merged")"
if [ -n "$warn_at" ] && [ -n "$fmt_at" ] && [ "$warn_at" -lt "$fmt_at" ]; then
  pass "verify untracked: warning precedes the first gate"
else
  fail "verify untracked: warning not first (warn=$warn_at fmt=$fmt_at)"
fi

# --- nup.sh ------------------------------------------------------------------
#
# nup.sh orchestrates nfu -> nfb -> git add (update paths only) -> nrp.
# Stubs record every invocation and its order, proving fail-fast stops,
# scoped staging, no commit, and NH_FLAKE forwarding from any working dir.

nup_bin="$tmpdir/nup-bin"
mkdir -p "$nup_bin"

cat >"$nup_bin/nix" <<'STUB'
#!/usr/bin/env bash
printf 'nix %s\n' "$*" >>"$STUB_NUP/log"
[ "${STUB_NUP_FAIL:-}" = nix ] && exit 1
exit 0
STUB

cat >"$nup_bin/git" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  show)
    case "$2" in
      HEAD:modules/home/tool-pins.json) f="$STUB_NUP/head-pins.json" ;;
      :modules/home/tool-pins.json) f="$STUB_NUP/idx-pins.json" ;;
      HEAD:flake.lock) f="$STUB_NUP/head-lock.json" ;;
      :flake.lock) f="$STUB_NUP/idx-lock.json" ;;
      *) exit 1 ;;
    esac
    [ -f "$f" ] || exit 1
    cat "$f"
    exit 0
    ;;
  diff)
    [ -n "${STUB_NUP_STAGED_DIFF:-}" ] && exit 1
    exit 0
    ;;
  *)
    printf 'git %s\n' "$*" >>"$STUB_NUP/log"
    [ "${STUB_NUP_FAIL:-}" = git ] && [ "${1:-}" = add ] && exit 1
    exit 0
    ;;
esac
STUB

cat >"$nup_bin/nh" <<'STUB'
#!/usr/bin/env bash
printf 'nh NH_FLAKE=%s %s\n' "${NH_FLAKE:-}" "$*" >>"$STUB_NUP/log"
[ "${STUB_NUP_FAIL:-}" = nh ] && exit 1
exit 0
STUB

cat >"$nup_bin/wl-copy" <<'STUB'
#!/usr/bin/env bash
cat >"$STUB_NUP/clipboard"
STUB

cat >"$nup_bin/pbcopy" <<'STUB'
#!/usr/bin/env bash
exit 1
STUB
chmod +x "$nup_bin/nix" "$nup_bin/git" "$nup_bin/nh" "$nup_bin/wl-copy" "$nup_bin/pbcopy"

nup_fixture() {
  fx="$tmpdir/nup-$1"
  mkdir -p "$fx/repo/scripts"
  cp "$repo_root/scripts/nup.sh" "$fx/repo/scripts/nup.sh"
  chmod +x "$fx/repo/scripts/nup.sh"
  cat >"$fx/repo/scripts/nfb.sh" <<'STUB'
#!/usr/bin/env bash
if [ "${1:-}" = --paths ]; then
  [ "${STUB_NUP_FAIL:-}" = nfb-paths ] && exit 1
  printf '%s\n' modules/home/tool-pins.json config/omp/herdr-omp-agent-state.ts
  exit 0
fi
printf 'nfb%s\n' "${*:+ $*}" >>"$STUB_NUP/log"
[ "${STUB_NUP_FAIL:-}" = nfb ] && exit 1
exit 0
STUB
  chmod +x "$fx/repo/scripts/nfb.sh"
  printf '{"omp":{"version":"19.5.1"},"herdr":{"version":"0.9.5"}}\n' >"$fx/head-pins.json"
  printf '{"omp":{"version":"19.5.1"},"herdr":{"version":"0.9.5"}}\n' >"$fx/idx-pins.json"
  printf '{"nodes":{"root":{},"nixpkgs":{"locked":{"rev":"aaaaaaa"}},"nixpkgs-unstable":{"locked":{"rev":"bbbbbbb"}}}}\n' >"$fx/head-lock.json"
  printf '{"nodes":{"root":{},"nixpkgs":{"locked":{"rev":"aaaaaaa"}},"nixpkgs-unstable":{"locked":{"rev":"bbbbbbb"}}}}\n' >"$fx/idx-lock.json"
  : >"$fx/log"
  export STUB_NUP="$fx"
  unset STUB_NUP_FAIL STUB_NUP_STAGED_DIFF
}

run_nup() { # args… — runs from $tmpdir (outside the repo) to test cwd independence
  RC=0
  OUT="$(cd "$tmpdir" && PATH="$nup_bin:$PATH" "$fx/repo/scripts/nup.sh" "$@" 2>"$fx/err")" || RC=$?
  ERR="$(cat "$fx/err")"
}

# --- case n1: happy path runs nfu -> nfb -> scoped git add -> nrp -> msg -----

nup_fixture happy
printf '{"omp":{"version":"19.5.2"},"herdr":{"version":"0.9.5"}}\n' >"$fx/idx-pins.json"
printf '{"nodes":{"root":{},"nixpkgs":{"locked":{"rev":"ccccccc"}},"nixpkgs-unstable":{"locked":{"rev":"bbbbbbb"}}}}\n' >"$fx/idx-lock.json"
WAYLAND_DISPLAY=wayland-1 run_nup
check_eq "nup happy: exit 0" 0 "$RC"
check_eq "nup happy: exact step log" \
  "nix flake update --flake $fx/repo
nfb
git add -- flake.lock modules/home/tool-pins.json config/omp/herdr-omp-agent-state.ts
git status --short
nh NH_FLAKE=$fx/repo os build" \
  "$(cat "$fx/log")"
check_eq "nup happy: never commits" 0 "$(grep -c '^git commit' "$fx/log" || true)"
check_eq "nup happy: clipboard gets commit message" \
  "Bump omp 19.5.2, nixpkgs" "$(cat "$fx/clipboard")"
case "$OUT" in
  *"copied to clipboard via wl-copy"*"Bump omp 19.5.2, nixpkgs"*)
    pass "nup happy: prints commit message and clipboard status" ;;
  *) fail "nup happy: commit message output missing" ;;
esac

# --- case n1b: no changes still runs nrp, skips clipboard --------------------

nup_fixture no-change
WAYLAND_DISPLAY=wayland-1 run_nup
check_eq "nup no-change: exit 0" 0 "$RC"
check_eq "nup no-change: nh os build still ran" 1 "$(grep -c '^nh ' "$fx/log" || true)"
if [ -e "$fx/clipboard" ]; then
  fail "nup no-change: clipboard was overwritten"
else
  pass "nup no-change: clipboard untouched"
fi
case "$OUT" in
  *"nothing changed"*) pass "nup no-change: reports nothing to commit" ;;
  *) fail "nup no-change: nothing-changed message missing" ;;
esac

# --- case n1c: no clipboard backend is non-fatal -----------------------------

nup_fixture no-clip
printf '{"omp":{"version":"19.5.2"},"herdr":{"version":"0.9.5"}}\n' >"$fx/idx-pins.json"
WAYLAND_DISPLAY="" run_nup
check_eq "nup no-clip: exit 0" 0 "$RC"
case "$OUT" in
  *"clipboard unavailable"*"Bump omp 19.5.2"*)
    pass "nup no-clip: still prints commit message without clipboard" ;;
  *) fail "nup no-clip: fallback message missing" ;;
esac

# --- case n2: nfu failure stops the pipeline ---------------------------------

nup_fixture fail-nfu
export STUB_NUP_FAIL=nix
run_nup
check_eq "nup fail-nfu: exit 1" 1 "$RC"
check_eq "nup fail-nfu: nfb never ran" 0 "$(grep -c '^nfb' "$fx/log" || true)"
check_eq "nup fail-nfu: git add never ran" 0 "$(grep -c '^git add' "$fx/log" || true)"
check_eq "nup fail-nfu: nh never ran" 0 "$(grep -c '^nh ' "$fx/log" || true)"

# --- case n3: nfb failure stops before git add and nrp -----------------------

nup_fixture fail-nfb
export STUB_NUP_FAIL=nfb
run_nup
check_eq "nup fail-nfb: exit 1" 1 "$RC"
check_eq "nup fail-nfb: nfu ran" 1 "$(grep -c '^nix flake update' "$fx/log" || true)"
check_eq "nup fail-nfb: git add never ran" 0 "$(grep -c '^git add' "$fx/log" || true)"
check_eq "nup fail-nfb: nh never ran" 0 "$(grep -c '^nh ' "$fx/log" || true)"

# --- case n4: git add failure stops before nrp -------------------------------

nup_fixture fail-git
export STUB_NUP_FAIL=git
run_nup
check_eq "nup fail-git: exit 1" 1 "$RC"
check_eq "nup fail-git: nh never ran" 0 "$(grep -c '^nh ' "$fx/log" || true)"

# --- case n5: --help and unknown flags ---------------------------------------

nup_fixture flags
run_nup --help
check_eq "nup --help: exit 0" 0 "$RC"
check_eq "nup --help: ran nothing" "" "$(cat "$fx/log")"
run_nup --nope
check_eq "nup bad flag: exit 2" 2 "$RC"
check_eq "nup bad flag: ran nothing" "" "$(cat "$fx/log")"

# --- case n6: missing dependency fails before mutating -----------------------

nup_fixture missing-dep
no_nh_bin="$fx/no-nh-bin"
mkdir -p "$no_nh_bin"
ln -sf "$nup_bin/nix" "$no_nh_bin/nix"
ln -sf "$nup_bin/git" "$no_nh_bin/git"
ln -sf "$(command -v jq)" "$no_nh_bin/jq"
RC=0
OUT="$(PATH="$no_nh_bin" "$BASH" "$fx/repo/scripts/nup.sh" 2>"$fx/err")" || RC=$?
ERR="$(cat "$fx/err")"
check_eq "nup missing nh: exit 1" 1 "$RC"
case "$ERR" in
  *"missing dependencies: nh"*) pass "nup missing nh: names nh" ;;
  *) fail "nup missing nh: missing dependency message absent" ;;
esac
check_eq "nup missing nh: ran nothing" "" "$(cat "$fx/log")"

# --- verdict -----------------------------------------------------------------


if [ "$fails" -ne 0 ]; then
  printf '\n%d check(s) failed\n' "$fails" >&2
  exit 1
fi
printf '\nall checks passed\n'
