#!/usr/bin/env bash
# check-hosts.sh — evaluate every host and print its system drvPath, marked
# against the last commit CI built (the baseline ref, `verified` by default).
# This is both the multi-host regression gate — `nix flake check` does not
# evaluate nixosConfigurations at all, so a typo in the host you are NOT sitting
# on stays invisible until the day you build it — and CI's build-matrix oracle:
# ONE evaluation pass answers "does every host still evaluate" and "which hosts
# must be built". Evaluation is architecture-independent, so the x86_64 hosts are
# checked from any host.
#
# A move is expected on a feature branch — the matrix hands exactly the movers to
# CI to build — so a move alone is reported, not failed. The failure cases are an
# evaluation error and a `--expect-unchanged <host>` host that moved (or cannot
# be proven unchanged).
#
# Usage: check-hosts.sh [options]; `--help` prints them.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

usage() {
  cat <<'EOF'
Usage: check-hosts.sh [options]
  --baseline <ref>           Baseline branch on origin (default: verified)
  --hosts <h1,h2>            Evaluate only this validated subset of flake hosts
  --matrix-hosts <h1,h2>     Restrict matrix JSON output to this validated subset
                             (all evaluated hosts still run; keeps CI policy in ci.yml)
  --expect-unchanged <host>  Repeatable; fail closed unless proven unchanged vs baseline
  --matrix-file <path>       Write JSON array of non-unchanged matrix hosts atomically
  --changed-json             Print ONLY the changed-hosts JSON array to stdout
                             (route all human progress/report lines to stderr)
EOF
}

baseline_ref=verified
hosts_arg=""
matrix_hosts_arg=""
matrix_file=""
changed_json=0
expect_unchanged=()

while [ $# -gt 0 ]; do
  case "$1" in
    --changed-json)
      changed_json=1
      shift
      continue
      ;;
    -h | --help)
      usage
      exit 0
      ;;
  esac
  # Every other option takes exactly one value, spelled `--opt value` or
  # `--opt=value`; rejecting a dangling option here keeps a typo from silently
  # swallowing the next flag as its value.
  opt="${1%%=*}"
  case "$1" in
    *=*)
      val="${1#*=}"
      shift
      ;;
    *)
      [ $# -ge 2 ] || {
        echo "!! $1 needs a value" >&2
        exit 2
      }
      val="$2"
      shift 2
      ;;
  esac
  case "$opt" in
    --baseline) baseline_ref="$val" ;;
    --hosts | --matrix-hosts)
      [ -n "$(printf '%s' "$val" | tr -d ' ,')" ] || {
        echo "!! $opt must name at least one host" >&2
        exit 2
      }
      if [ "$opt" = --hosts ]; then hosts_arg="$val"; else matrix_hosts_arg="$val"; fi
      ;;
    --matrix-file) matrix_file="$val" ;;
    --expect-unchanged) expect_unchanged+=("$val") ;;
    *)
      echo "!! unknown argument '$opt'" >&2
      usage >&2
      exit 2
      ;;
  esac
done

# An empty value is an argument error, not a sane default: a blank ref would
# otherwise quietly degrade to "compare against nothing".
if [ -z "$baseline_ref" ]; then
  echo "!! --baseline must not be empty" >&2
  exit 2
fi

# In `--changed-json` mode stdout carries the JSON array alone; every human line
# goes to fd 3, so a stray log line cannot corrupt the parseable output.
if [ "$changed_json" -eq 1 ]; then
  exec 3>&2
else
  exec 3>&1
fi

# Nix evaluates only git-TRACKED paths — a tracked file's working-tree edits
# (staged or not) are seen, an untracked one is simply not there, so evaluation
# fails with "Path 'X' … is not tracked by Git" — loud, but only if you get that
# far. Warn before the run, not after: a green result on a stale tree is worse
# than a red one. The `-z` + NUL-delimited read loop below keeps a path holding a
# space or a `*` from splitting into bogus filenames.
if [ -n "$(git ls-files --others --exclude-standard)" ]; then
  echo "!! WARNING: untracked files — nix will NOT see these:" >&2
  while IFS= read -r -d '' f; do
    printf '!!   %s\n' "$f" >&2
  done < <(git ls-files --others --exclude-standard -z)
  echo "!! Run 'git add' before trusting a green result below." >&2
  echo >&2
fi

# The host list is DERIVED from the flake, not restated here: a hardcoded list
# would silently stop covering a host the moment one is added to flake.nix.
flake_hosts="$(nix eval --raw .#nixosConfigurations \
  --apply 'cs: builtins.concatStringsSep " " (builtins.attrNames cs)')"
if [ -z "$flake_hosts" ]; then
  echo "!! No nixosConfigurations found in the flake." >&2
  exit 1
fi

# A typo in a guard or a host list must fail here, not pass by never matching a
# host. `--matrix-hosts` and `--expect-unchanged` must additionally lie inside
# the evaluated set, or their answer would be silently empty.
in_flake() {
  case " $flake_hosts " in
    *" $1 "*) return 0 ;;
    *) return 1 ;;
  esac
}
in_evaluated() {
  case " $HOSTS " in
    *" $1 "*) return 0 ;;
    *) return 1 ;;
  esac
}

for want in ${expect_unchanged[@]+"${expect_unchanged[@]}"}; do
  in_flake "$want" || {
    echo "!! --expect-unchanged '$want' is not in the flake (have: $flake_hosts)" >&2
    exit 2
  }
done

# Naming hosts restricts the evaluation to that set; with none, all are checked.
HOSTS="$flake_hosts"
if [ -n "$hosts_arg" ]; then
  HOSTS=""
  for want in $(printf '%s' "$hosts_arg" | tr ',' ' '); do
    in_flake "$want" || {
      echo "!! --hosts '$want' is not in the flake (have: $flake_hosts)" >&2
      exit 2
    }
    HOSTS="${HOSTS}${HOSTS:+ }${want}"
  done
fi

for want in ${expect_unchanged[@]+"${expect_unchanged[@]}"}; do
  in_evaluated "$want" || {
    echo "!! --expect-unchanged '$want' is not an evaluated host (have: $HOSTS)" >&2
    exit 2
  }
done

matrix_hosts="$HOSTS"
if [ -n "$matrix_hosts_arg" ]; then
  matrix_hosts=""
  for want in $(printf '%s' "$matrix_hosts_arg" | tr ',' ' '); do
    in_flake "$want" || {
      echo "!! --matrix-hosts '$want' is not in the flake (have: $flake_hosts)" >&2
      exit 2
    }
    in_evaluated "$want" || {
      echo "!! --matrix-hosts '$want' is not an evaluated host (have: $HOSTS)" >&2
      exit 2
    }
    matrix_hosts="${matrix_hosts}${matrix_hosts:+ }${want}"
  done
fi

# The reference is fetched as a flake by REVISION, not read from the local
# checkout: its drvPath must be evaluated against the flake.lock that commit
# shipped — a lock bump legitimately moves every host, and evaluating the old
# tree with the new lock would hide exactly that.
slug="${GITHUB_REPOSITORY:-}"
if [ -z "$slug" ]; then
  slug="$({ git remote get-url origin 2>/dev/null || true; } |
    sed -E 's#^(git@[^:]+:|https://[^/]+/)##; s#\.git$##')"
fi
baseline_sha="$({ git ls-remote origin "refs/heads/${baseline_ref}" 2>/dev/null || true; } | cut -f1)"
if [ -z "$baseline_sha" ]; then
  echo "-- no '${baseline_ref}' ref reachable from origin — moves cannot be reported," >&2
  echo "   evaluating for correctness only." >&2
else
  echo "-- baseline: ${baseline_ref} @ ${baseline_sha}" >&2
fi

# stderr is deliberately NOT captured for the local evaluation: Nix emits
# `warnings` as evaluation traces there, and hiding them would remove the
# diagnostics this gate exists to surface.
status=0
tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT
current="$tmpdir/current"
: >"$current"

note() {
  case "$1" in
    unchanged) printf 'unchanged vs %s' "$baseline_ref" ;;
    moved) printf 'MOVED vs %s' "$baseline_ref" ;;
    unknown) printf 'baseline unavailable' ;;
    *) printf 'no %s ref to compare' "$baseline_ref" ;;
  esac
}

for host in $HOSTS; do
  echo "-- evaluating ${host}" >&3
  if ! drv="$(nix eval --raw ".#nixosConfigurations.${host}.config.system.build.toplevel.drvPath")"; then
    printf '   %s: EVAL FAILED\n' "$host" >&2
    status=1
    continue
  fi

  state=unverified
  if [ -n "$baseline_sha" ]; then
    attr="nixosConfigurations.${host}.config.system.build.toplevel.drvPath"
    # A failing baseline eval is not an error by itself — it only means there is
    # no proven prior build for this host. Its stderr is printed rather than
    # discarded: only that distinguishes "host absent on the baseline" from a
    # broken eval (no network, GitHub rate limit).
    base_err="$tmpdir/base-err.${host}"
    if base="$(nix eval --raw "github:${slug}/${baseline_sha}#${attr}" 2>"$base_err")"; then
      if [ "$drv" = "$base" ]; then state=unchanged; else state=moved; fi
    else
      state=unknown
      printf '   %s: no baseline drvPath — cannot tell whether it moved\n' "$host" >&2
      sed 's/^/     /' "$base_err" >&2
    fi
  fi

  printf '%-8s %s  [%s]\n' "$host" "$drv" "$(note "$state")" >&3
  printf '%s %s %s\n' "$host" "$drv" "$state" >>"$current"
done

# The build matrix: every matrix host whose state is NOT `unchanged` — `moved`,
# `unknown` (no proven prior build) and `unverified` alike. That is the
# safe-to-build fallback: an unprovable host must be built, never skipped.
matrix_json=""
for host in $matrix_hosts; do
  state="$(awk -v h="$host" '$1 == h { print $3 }' "$current")"
  [ "$state" = unchanged ] && continue
  matrix_json="${matrix_json}${matrix_json:+,}\"${host}\""
done
matrix_json="[${matrix_json}]"

# Write the matrix only once every evaluation has completed successfully: a
# half-evaluated tree must not hand CI a list it would build as if complete.
# The temp file + copy keeps the destination from ever being read half-written.
if [ -n "$matrix_file" ] && [ "$status" -eq 0 ]; then
  printf '%s\n' "$matrix_json" >"$tmpdir/matrix.json"
  cp "$tmpdir/matrix.json" "$matrix_file"
fi
if [ "$changed_json" -eq 1 ]; then
  printf '%s\n' "$matrix_json"
fi

# The guard: a host named here must be proven byte-identical to the baseline. A
# move is the failure it exists for; so is an unprovable state — silently passing
# a guard whose comparison never ran is the failure mode this gate prevents.
for want in ${expect_unchanged[@]+"${expect_unchanged[@]}"}; do
  state="$(awk -v h="$want" '$1 == h { print $3 }' "$current")"
  case "$state" in
    unchanged) printf 'ok   %s: unchanged vs %s\n' "$want" "$baseline_ref" >&3 ;;
    moved)
      echo "!! ${want} moved vs ${baseline_ref} — the change reaches it unintentionally." >&2
      status=1
      ;;
    unknown)
      echo "!! cannot prove ${want} unchanged: no baseline drvPath for it." >&2
      status=1
      ;;
    "")
      echo "!! cannot prove ${want} unchanged: it did not evaluate." >&2
      status=1
      ;;
    *)
      echo "!! cannot prove ${want} unchanged: no '${baseline_ref}' ref to compare against." >&2
      status=1
      ;;
  esac
done

exit "$status"
