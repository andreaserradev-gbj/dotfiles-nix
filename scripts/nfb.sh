#!/usr/bin/env bash
# nfb.sh — bump the pinned upstream tools (omp, herdr, herdr-app, herdr-core) to
# their latest release: modules/home/tool-pins.json (version + the x86_64-linux
# hash), the matching `?ref=` in flake.nix for the tools that have a flake input,
# each tool's vendored assets, then re-lock just those inputs. TTY-interactive by
# design — the git diff is the review surface — and with no TTY the bump loop
# reports and writes nothing. It never runs the full `nix flake update`: that
# stays `nfu`'s job.
#
# The `?ref=` must stay a LITERAL in flake.nix, which is why this script rewrites
# it instead of Nix deriving it from tool-pins.json (owner of that rule: the omp
# input in flake.nix).
#
# Exit codes: 0 ran to completion (applied, declined, or nothing new);
#             1 a check or an apply failed, or a dependency is missing;
#             2 usage error.
set -euo pipefail

usage() {
  cat <<'EOF'
nfb — bump the pinned tools (omp, herdr, herdr-app, herdr-core) to their latest
upstream release.

usage: nfb.sh [--help]

For each tool in turn: reports whether a newer release exists and, on a TTY,
asks before writing. A bump updates modules/home/tool-pins.json (version + the
x86_64-linux hash), re-vendors each tool's vendored assets (herdr's agent
asset), and — for the tool with a flake input (omp) — rewrites the `?ref=` in
flake.nix and re-locks that input. Without a TTY it only reports.

herdr-app and herdr-core come from releases.herdr.dev manifests, not the GitHub
API, and carry an EXTRA relationship: the app refuses to run against a core
older than its `core_min`. The core is bumped first, and the app's bump is
refused when its `core_min` is newer than the core that would be pinned.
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
for c in jq wget nix git cmp; do
  command -v "$c" >/dev/null 2>&1 || missing+=" $c"
done
if [ -n "$missing" ]; then
  printf 'nfb: missing dependencies:%s\n' "$missing" >&2
  exit 1
fi

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"
pins_file="modules/home/tool-pins.json"
flake_file="flake.nix"

[ -f "$pins_file" ] || {
  printf 'nfb: %s not found (run from a checkout of this repo)\n' "$pins_file" >&2
  exit 1
}

# One scratch directory for every temp file this run makes, removed on ANY exit
# path — a fail inside a loop leaves no pins file, no half-fetched asset and no
# dependency tree behind. `mktemp -p "$tmpdir"` is how the helpers below place
# theirs; nothing else may call bare `mktemp`.
tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

# Tool table. Order matters only for the prompts (omp first, the fast-moving one).
tools=(omp herdr)
declare -A slug=(
  [omp]=can1357/oh-my-pi
  [herdr]=herdrdev/herdr
)
declare -A asset=(
  [omp]=omp-linux-x64
  [herdr]=herdr-linux-x86_64
)
# The subset of tools that also have a flake input whose `?ref=` this script owns.
# herdr is absent by design: its input was removed (nothing bound it — the package
# is the prebuilt FOD), so its pin lives only in tool-pins.json and
# rewrite_ref/relock have nothing to touch for it.
declare -A flake_input=([omp]=1)

# Vendored assets, in lockstep with each tool's binary: upstream path at the
# tag -> this repo's copy -> a guard regex the fetched file must match (catches
# an upstream path/format change before it is vendored) and a marker regex
# whose matched line is reported old -> new on re-vendor. Tools without
# vendored assets simply declare no <tool>_asset_* arrays.
#
# SC2034 is disabled for this BLOCK only: shellcheck cannot see that
# fetch/write_vendored_assets read these arrays through `local -n` namerefs. A
# file-level disable would also hide a genuinely unused variable, so keep the
# directive here, next to the declarations it excuses.
# shellcheck disable=SC2034
{
  herdr_asset_up=(src/integration/assets/omp/herdr-agent-state.ts)
  herdr_asset_dest=(config/omp/herdr-omp-agent-state.ts)
  herdr_asset_guard=('^// HERDR_INTEGRATION_ID=omp$')
  herdr_asset_marker=('^// HERDR_INTEGRATION_VERSION=')
}

# The Mac is aarch64-darwin: it edits the repo but builds no host, so the asset
# digest cannot be cross-checked there. Everything else is pinned for x86_64-linux.
case "$(uname -m)" in
  x86_64) host_system="x86_64-linux" ;;
  *) host_system="" ;;
esac
if [ -z "$host_system" ]; then
  printf 'nfb: %s — asset digests will not be cross-checked locally\n' "$(uname -m)" >&2
fi

# Any abort leaves nothing half-written: every check runs before the write.
fail() {
  printf '!! %s\n' "$1" >&2
  exit 1
}

# rewrite_ref TOOL TAG — point the one input URL for that tool's repo at TAG.
# Skipped for a tool with no flake input (herdr). Anchored on the repo slug
# (unique in flake.nix) and asserted afterwards: a silent no-match would leave the
# pin table and the input ref disagreeing, which is the failure this exists to
# prevent.
rewrite_ref() {
  local tool="$1" tag="$2" n
  [ -n "${flake_input[$tool]:-}" ] || return 0
  local repo_slug="${slug[$tool]}"
  sed -i -E "s|(github:${repo_slug}\?ref=)v[^\"]*|\1${tag}|" "$flake_file"
  n="$(grep -c "github:${repo_slug}?ref=${tag}" "$flake_file" || true)"
  if [ "$n" != "1" ]; then
    fail "flake.nix: expected exactly one 'github:${repo_slug}?ref=${tag}' after the rewrite, found ${n}"
  fi
}

# relock TOOL TAG — re-resolve just that input, and only when the lock does not
# already name TAG (so a routine run is silent, and a run interrupted between the
# pin write and the lock heals itself next time). Skipped for a tool with no flake
# input (herdr). Staging is for the review surface, not visibility: nix reads a
# tracked file's working-tree edits either way, so the pin table and `?ref=` are
# added only to keep the bump one reviewable, committable set.
relock() {
  local tool="$1" tag="$2" locked
  [ -n "${flake_input[$tool]:-}" ] || return 0
  locked="$(jq -r --arg t "$tool" '.nodes[$t].original.ref // empty' flake.lock)"
  if [ "$locked" = "$tag" ]; then
    return 0
  fi
  printf '   flake.lock: %s %s -> %s, re-locking\n' "$tool" "${locked:-<absent>}" "$tag"
  git add -- "$pins_file" "$flake_file"
  nix flake update --flake "$repo_root" "$tool"
  git add -- flake.lock
}

# applied_status TOOL — what a write of that tool actually touched, said once so
# the prompt output never claims a re-lock for a pin-only tool.
applied_status() {
  if [ -n "${flake_input[$1]:-}" ]; then
    printf 'pin file + flake.nix ref + flake.lock re-locked'
  else
    printf 'pin file only: no flake.nix ref, no lock'
  fi
}

# tool_has_vendored_assets TOOL — true when that tool declares vendored assets.
tool_has_vendored_assets() {
  declare -p "${1}_asset_up" >/dev/null 2>&1
}

# fetch_vendored_assets TOOL TAG — fetch + validate each vendored asset into the
# scratch dir, appending the paths to the global tmp_assets. Nothing in the repo
# is written here, so a failure leaves the tool's bump wholly unwritten.
fetch_vendored_assets() {
  local -n ups="$1_asset_up" guards="$1_asset_guard"
  local tool="$1" tag="$2" i tmp
  for i in "${!ups[@]}"; do
    tmp="$(mktemp -p "$tmpdir")"
    wget -qO "$tmp" "https://raw.githubusercontent.com/${slug[$tool]}/${tag}/${ups[$i]}" ||
      fail "$tool: cannot fetch ${ups[$i]} at ${tag} — nothing written"
    grep -qE -- "${guards[$i]}" "$tmp" ||
      fail "$tool: ${ups[$i]} does not match guard ${guards[$i]} — nothing written"
    tmp_assets+=("$tmp")
  done
}

# write_vendored_assets TOOL — copy the fetched temp files over the repo
# copies. The marker line is REPORTED, never the decision rule: a
# same-marker content change must still land, and it shows up in the git
# diff for review.
write_vendored_assets() {
  local -n ups="$1_asset_up" dests="$1_asset_dest" markers="$1_asset_marker"
  local i dest tmp old new
  for i in "${!ups[@]}"; do
    dest="${dests[$i]}"
    tmp="${tmp_assets[$i]}"
    if cmp -s "$tmp" "$dest"; then
      printf '   %s: unchanged\n' "$dest"
    else
      old="$(grep -m1 -E -- "${markers[$i]}" "$dest" || true)"
      new="$(grep -m1 -E -- "${markers[$i]}" "$tmp" || true)"
      cp "$tmp" "$dest"
      printf '   %s: re-vendored (%s -> %s)\n' "$dest" "${old:-<absent>}" "${new:-<absent>}"
    fi
  done
}

# ---- manifest-sourced tools: herdr-app / herdr-core ----
#
# These two are NOT GitHub releases. Each publishes a JSON manifest with the
# version, a `core_min` (app only) and per-target `{url, sha256}`; the URL is on
# releases.herdr.dev, so there is no tag to rewrite in flake.nix and no flake
# input to re-lock. Same trust shape as the others: the pin is the record.
#
# ORDER IS LOAD-BEARING: the core is bumped before the app, because the app's
# guard compares its `core_min` against the core that will be pinned. Bumping the
# app first would either refuse a legitimate pair or accept an unusable one.
manifest_tools=(herdr-core herdr-app)

# manifest_latest TOOL — the release manifest, or fail.
manifest_latest() {
  local tool="$1" kind
  case "$tool" in
    herdr-app) kind=app ;;
    herdr-core) kind=core ;;
    *) fail "$tool: not a manifest-sourced tool" ;;
  esac
  wget -qO- --timeout=30 --tries=2 "https://releases.herdr.dev/${kind}/latest.json"
}

# semver_lt A B — true when A is strictly older than B, by dotted-numeric
# comparison. `sort -V` is what knows that 0.1.9 < 0.1.23.
semver_lt() {
  [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -1)" = "$1" ]
}

# manifest_bump TOOL — report or apply one manifest-sourced bump.
manifest_bump() {
  local tool="$1" rel cur new sri url hex h fetched tmp_pins core_min pinned_core
  rel="$(manifest_latest "$tool")" || {
    printf '!! %s: release manifest request failed\n' "$tool" >&2
    failed=1
    return 0
  }
  new="$(jq -er '.version' <<<"$rel")" || {
    printf '!! %s: manifest carries no version\n' "$tool" >&2
    failed=1
    return 0
  }
  [[ $new =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || {
    printf '!! %s: manifest version %s is not X.Y.Z\n' "$tool" "$new" >&2
    failed=1
    return 0
  }
  cur="$(jq -r --arg t "$tool" '.[$t].version' "$pins_file")"

  if [ "$new" = "$cur" ]; then
    printf '%s: v%s (current)\n' "$tool" "$new"
    return 0
  fi
  if [ ! -t 0 ]; then
    printf '%s: %s -> %s available (not applied: no TTY)\n' "$tool" "$cur" "$new"
    return 0
  fi
  printf 'bump %s %s -> %s ? [y/N] ' "$tool" "$cur" "$new"
  local reply
  read -r reply || reply=""
  case "$reply" in
    [yY]*) ;;
    *)
      printf '%s: skipped\n' "$tool"
      return 0
      ;;
  esac

  # Resolved BEFORE the write: a manifest missing the linux-x86_64 target must
  # leave the pin table untouched. The Mac cannot download the asset, so it
  # hashes from the manifest alone (which is what the pin is, either way).
  url="$(jq -er '.targets."linux-x86_64".url' <<<"$rel")" ||
    fail "$tool: manifest has no linux-x86_64 target — nothing written"
  hex="$(jq -er '.targets."linux-x86_64".sha256' <<<"$rel")" ||
    fail "$tool: manifest has no linux-x86_64 sha256 — nothing written"
  h="$(nix hash convert --hash-algo sha256 --from base16 --to sri "$hex")" ||
    fail "$tool: cannot convert the manifest hash — nothing written"
  # Cross-check the manifest against the bytes: unlike a GitHub digest there is
  # nothing else to corroborate a vendor-hosted manifest.
  if [ "$host_system" = "x86_64-linux" ]; then
    fetched="$(nix store prefetch-file --json --hash-type sha256 "$url" | jq -r .hash)" ||
      fail "$tool: cannot fetch ${url} — nothing written"
    [ "$fetched" = "$h" ] ||
      fail "$tool: manifest hash ${h} != downloaded ${fetched} — nothing written"
    printf '   x86_64-linux: verified against the downloaded asset\n'
  fi
  sri="$h"

  # The app refuses a core older than its `core_min` (its setup screen would ask
  # to install one), so a bump that would create that pair is refused here.
  if [ "$tool" = herdr-app ]; then
    # `// empty` makes an absent core_min read as an empty string, which is the
    # no-constraint case; a malformed manifest is not silently treated that way.
    core_min="$(jq -r '.core_min // empty' <<<"$rel")"
    pinned_core="$(jq -r '."herdr-core".version' "$pins_file")"
    if [ -n "$core_min" ] && semver_lt "$pinned_core" "$core_min"; then
      fail "$tool: v${new} needs herdr-core >= ${core_min}, but the pin holds ${pinned_core} — bump herdr-core first, nothing written"
    fi
  fi

  tmp_pins="$(mktemp -p "$tmpdir")"
  if [ "$tool" = herdr-app ]; then
    jq --indent 2 \
      --arg v "$new" --arg x "$sri" --arg m "$core_min" \
      '."herdr-app".version = $v
       | ."herdr-app".["x86_64-linux"] = $x
       | (if $m == "" then del(."herdr-app".core_min) else ."herdr-app".core_min = $m end)' \
      "$pins_file" >"$tmp_pins"
  else
    jq --indent 2 \
      --arg t "$tool" --arg v "$new" --arg x "$sri" \
      '.[$t].version = $v | .[$t]["x86_64-linux"] = $x' \
      "$pins_file" >"$tmp_pins"
  fi
  mv "$tmp_pins" "$pins_file"

  printf 'nfb: %s %s -> %s applied (%s)\n' "$tool" "$cur" "$new" "$(applied_status "$tool")"
  git status --short
}

failed=0

# Manifest-sourced tools first, and the core before the app: the app's guard
# reads the core pin, so the pair has to move in that order. Both run before the
# GitHub loop only so the prompts appear in a stable order.
for tool in "${manifest_tools[@]}"; do
  manifest_bump "$tool"
done

for tool in "${tools[@]}"; do
  cur="$(jq -r --arg t "$tool" '.[$t].version' "$pins_file")"
  api="https://api.github.com/repos/${slug[$tool]}/releases/latest"

  rel="$(wget -qO- --timeout=30 --tries=2 "$api")" || {
    printf '!! %s: GitHub API request failed (%s)\n' "$tool" "$api" >&2
    failed=1
    continue
  }
  tag="$(jq -er '.tag_name' <<<"$rel")" || {
    printf '!! %s: release JSON carries no tag_name\n' "$tool" >&2
    failed=1
    continue
  }
  # The tag feeds the `sed -i -E "s|…|\1${tag}|"` replacement and the `grep`
  # assertion in rewrite_ref(); anything but vX.Y.Z could break out of either.
  # Non-fatal like the checks above, so the other tool is still checked.
  [[ $tag =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || {
    printf '!! %s: release tag %s is not vX.Y.Z\n' "$tool" "$tag" >&2
    failed=1
    continue
  }
  new="${tag#v}"

  # String comparison, not semver ordering: unequal is offered, equal is current.
  # The prompt shows both values, so a retracted/odd tag is visible there.
  if [ "$new" = "$cur" ]; then
    printf '%s: v%s (current)\n' "$tool" "$new"
    relock "$tool" "$tag"
    continue
  fi

  if [ ! -t 0 ]; then
    printf '%s: %s -> %s available (not applied: no TTY)\n' "$tool" "$cur" "$new"
    continue
  fi

  printf 'bump %s %s -> %s ? [y/N] ' "$tool" "$cur" "$new"
  read -r reply || reply=""
  case "$reply" in
    [yY]*) ;;
    *)
      printf '%s: skipped\n' "$tool"
      continue
      ;;
  esac

  # ---- resolve + verify the asset hash (no writes yet) ----
  name="${asset[$tool]}"
  if [ -z "$(jq -r --arg n "$name" '[.assets[]|select(.name==$n)][0].name // empty' <<<"$rel")" ]; then
    fail "$tool: asset ${name} missing from ${tag} — nothing written"
  fi
  url="https://github.com/${slug[$tool]}/releases/download/${tag}/${name}"
  digest="$(jq -r --arg n "$name" '[.assets[]|select(.name==$n)][0].digest // empty' <<<"$rel")"
  if [ -n "$digest" ]; then
    h="$(nix hash convert --hash-algo sha256 --from base16 --to sri "${digest#sha256:}")"
  else
    printf '   no digest for %s; downloading to hash\n' "$name"
    h="$(nix store prefetch-file --json --hash-type sha256 "$url" | jq -r .hash)"
  fi
  if [ -n "$host_system" ]; then
    fetched="$(nix store prefetch-file --json --hash-type sha256 "$url" | jq -r .hash)"
    [ "$fetched" = "$h" ] ||
      fail "$tool: ${name} digest ${h} != downloaded ${fetched} — nothing written"
    printf '   x86_64-linux: verified against the downloaded asset\n'
  fi

  # ---- vendored assets: fetch + validate to temp files, still before any write ----
  tmp_assets=()
  if tool_has_vendored_assets "$tool"; then
    fetch_vendored_assets "$tool" "$tag"
  fi

  # ---- write the pin table, the input ref, then the assets ----
  tmp_pins="$(mktemp -p "$tmpdir")"
  jq --indent 2 \
    --arg t "$tool" --arg v "$new" --arg x "$h" \
    '.[$t].version = $v | .[$t]["x86_64-linux"] = $x' \
    "$pins_file" >"$tmp_pins"
  mv "$tmp_pins" "$pins_file"

  rewrite_ref "$tool" "$tag"

  if tool_has_vendored_assets "$tool"; then
    write_vendored_assets "$tool"
  fi

  # ---- re-lock just this input (helper stages first) ----
  relock "$tool" "$tag"

  printf 'nfb: %s %s -> %s applied (%s)\n' "$tool" "$cur" "$new" "$(applied_status "$tool")"
  git status --short
  if [ "$tool" = herdr ]; then
    printf '!! manual: npx skills add herdrdev/herdr --skill herdr -g   (the herdr skill is npx-managed, not vendored)\n'
  fi
done

# A move is reported by check-hosts.sh against `verified`; nothing is recorded.
printf 'next: git diff -> ./scripts/check-hosts.sh -> nrp -> PR per doc/workflow.md\n'
exit "$failed"
