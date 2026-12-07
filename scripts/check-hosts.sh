#!/usr/bin/env bash
# check-hosts.sh — evaluate EVERY host and print its system drvPath, marked
# against the last commit CI built (the `verified` ref). This is the multi-host
# regression gate: `nix flake check` does not evaluate nixosConfigurations at
# all, so a typo in the host you are NOT sitting on stays invisible until the day
# you build it. Evaluation is architecture-independent, so the x86_64 hosts are
# checked from any host.
#
# A move is expected on a feature branch — `changed-hosts.sh` hands exactly the
# movers to CI to build — so a move alone is reported, not failed. The failure
# cases are an evaluation error and a `--expect-unchanged <host>` host that moved
# (or cannot be proven unchanged).
#
# Usage: check-hosts.sh [--expect-unchanged <host>]...
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

expect_unchanged=()
while [ $# -gt 0 ]; do
  case "$1" in
    --expect-unchanged)
      [ $# -ge 2 ] || {
        echo "!! --expect-unchanged needs a host name" >&2
        exit 2
      }
      expect_unchanged+=("$2")
      shift 2
      ;;
    --expect-unchanged=*)
      expect_unchanged+=("${1#*=}")
      shift
      ;;
    *)
      echo "!! unknown argument '$1' (usage: $0 [--expect-unchanged <host>]...)" >&2
      exit 2
      ;;
  esac
done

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
HOSTS="$(nix eval --raw .#nixosConfigurations \
  --apply 'cs: builtins.concatStringsSep " " (builtins.attrNames cs)')"
if [ -z "$HOSTS" ]; then
  echo "!! No nixosConfigurations found in the flake." >&2
  exit 1
fi

# A typo in a guard must fail here, not pass by never matching a host.
for want in ${expect_unchanged[@]+"${expect_unchanged[@]}"}; do
  case " $HOSTS " in
    *" $want "*) ;;
    *)
      echo "!! --expect-unchanged '$want' is not in the flake (have: $HOSTS)" >&2
      exit 2
      ;;
  esac
done

# The reference is fetched as a flake by REVISION, not read from the local
# checkout: its drvPath must be evaluated against the flake.lock that commit
# shipped — a lock bump legitimately moves every host, and evaluating the old
# tree with the new lock would hide exactly that.
slug="${GITHUB_REPOSITORY:-}"
if [ -z "$slug" ]; then
  slug="$({ git remote get-url origin 2>/dev/null || true; } |
    sed -E 's#^(git@[^:]+:|https://[^/]+/)##; s#\.git$##')"
fi
baseline_sha="$({ git ls-remote origin refs/heads/verified 2>/dev/null || true; } | cut -f1)"
if [ -z "$baseline_sha" ]; then
  echo "-- no 'verified' ref reachable from origin — moves cannot be reported," >&2
  echo "   evaluating for correctness only." >&2
else
  echo "-- baseline: verified @ ${baseline_sha}" >&2
fi

# stderr is deliberately NOT captured for the local evaluation: Nix emits
# `warnings` as evaluation traces there, and hiding them would remove the
# diagnostics this gate exists to surface.
status=0
tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT
current="$tmpdir/current"

note() {
  case "$1" in
    unchanged) printf 'unchanged vs verified' ;;
    moved) printf 'MOVED vs verified' ;;
    unknown) printf 'baseline unavailable' ;;
    *) printf 'no verified ref to compare' ;;
  esac
}

for host in $HOSTS; do
  echo "-- evaluating ${host}"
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

  printf '%-8s %s  [%s]\n' "$host" "$drv" "$(note "$state")"
  printf '%s %s %s\n' "$host" "$drv" "$state" >>"$current"
done

# The guard: a host named here must be proven byte-identical to the baseline. A
# move is the failure it exists for; so is an unprovable state — silently passing
# a guard whose comparison never ran is the failure mode this gate prevents.
for want in ${expect_unchanged[@]+"${expect_unchanged[@]}"}; do
  state="$(awk -v h="$want" '$1 == h { print $3 }' "$current")"
  case "$state" in
    unchanged) printf 'ok   %s: unchanged vs verified\n' "$want" ;;
    moved)
      echo "!! ${want} moved vs verified — the change reaches it unintentionally." >&2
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
      echo "!! cannot prove ${want} unchanged: no 'verified' ref to compare against." >&2
      status=1
      ;;
  esac
done

exit "$status"
