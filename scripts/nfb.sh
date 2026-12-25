#!/usr/bin/env bash
# nfb.sh — bump the pinned upstream tools (herdr-core, herdr-app, herdr-nvim, omp,
# herdr, mddog, antigravity-cli, antigravity-hub, antigravity-ide) to their
# latest release: modules/home/tool-pins.json (version, download url and the
# x86_64-linux hash) and each tool's vendored assets. Every tool is PIN-ONLY: no
# host has a flake input for any of them, so there is no `?ref=` to rewrite and no
# lock to re-resolve. TTY-interactive by design — the git diff is the review
# surface — and with no TTY the bump loop reports and writes nothing. It never
# runs `nix flake update`: that stays `nfu`'s job.
#
# Release SOURCES behind one engine: GitHub releases (omp, herdr, mddog,
# herdr-nvim), releases.herdr.dev manifests (herdr-core, herdr-app), and the
# three Antigravity upstream endpoints (antigravity-cli, antigravity-hub,
# antigravity-ide). Only the two adapter operations below know which; the engine
# does not.
#
# Exit codes: 0 ran to completion (applied, declined, or nothing new);
#             1 a check or an apply failed, or a dependency is missing;
#             2 usage error.
set -euo pipefail

usage() {
  cat <<'EOF'
nfb — bump the pinned tools (herdr-core, herdr-app, herdr-nvim, omp, herdr, mddog,
antigravity-cli, antigravity-hub, antigravity-ide) to their latest upstream
release.

usage: nfb.sh [--help | --paths]

  --paths   print the repo-relative paths nfb manages (one per line) and exit.

For each tool in turn: reports whether a newer release exists and, on a TTY,
asks before writing. A bump updates modules/home/tool-pins.json (version, the
download url and the x86_64-linux hash) and re-vendors each tool's vendored
assets (herdr's agent asset). Nothing touches flake.nix or flake.lock: all five
are pin-only.
Without a TTY it only reports.

herdr-app and herdr-core come from releases.herdr.dev manifests, not the GitHub
API, and carry an EXTRA relationship: the app refuses to run against a core
older than its `core_min`. The core is bumped first, and the app's bump is
refused when its `core_min` is newer than the core that would be pinned.
EOF
}

list_paths=0
case "${1:-}" in
  --help | -h)
    usage
    exit 0
    ;;
  --paths)
    list_paths=1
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

[ -f "$pins_file" ] || {
  printf 'nfb: %s not found (run from a checkout of this repo)\n' "$pins_file" >&2
  exit 1
}

# One scratch directory for every temp file this run makes, removed on ANY exit
# path — a fail inside a loop leaves no pins file, no half-fetched asset and no
# dependency tree behind. The helpers below use the BSD+GNU `mktemp <template>`
# form; nothing else may call bare `mktemp`.
tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

# Tool table and execution order. ORDER IS LOAD-BEARING: the core is bumped
# before the app, because the app's `core_min` guard compares against the core
# that will be pinned. Bumping the app first would either refuse a legitimate
# pair or accept an unusable one. omp then herdr keeps the prompts in the order
# users are used to.
all_tools=(herdr-core herdr-app herdr-nvim omp herdr mddog antigravity-cli antigravity-hub antigravity-ide)

declare -A source_kind=(
  [herdr-core]=manifest
  [herdr-app]=manifest
  [herdr-nvim]=github
  [omp]=github
  [herdr]=github
  [mddog]=github
  [antigravity-cli]=agy-cli
  [antigravity-hub]=agy-hub
  [antigravity-ide]=agy-ide
)
# Manifest tools: which manifest path on releases.herdr.dev publishes them.
declare -A manifest_kind=(
  [herdr-core]=core
  [herdr-app]=app
)
# GitHub tools: repository and the release asset name pinned for x86_64-linux.
declare -A slug=(
  [herdr-nvim]=ChmaraX/herdr-nvim
  [omp]=can1357/oh-my-pi
  [herdr]=herdrdev/herdr
  [mddog]=qu8n/mddog
)
declare -A asset=(
  [herdr-nvim]=herdr-nvim-app-x86_64-unknown-linux-gnu.tar.gz
  [omp]=omp-linux-x64
  [herdr]=herdr-linux-x86_64
  [mddog]=mdd-linux-x86_64.tar.gz
)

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

# prefetch_sri URL [ALGO] [NAME] — the SRI hash of that URL's bytes (default
# sha256). Pass NAME when the URL contains %20, which `nix store prefetch-file`
# otherwise rejects as an illegal store-path character.
prefetch_sri() {
  local url="$1" algo="${2:-sha256}" name="${3:-}"
  if [ -n "$name" ]; then
    nix store prefetch-file --json --hash-type "$algo" --name "$name" "$url" | jq -r .hash
  else
    nix store prefetch-file --json --hash-type "$algo" "$url" | jq -r .hash
  fi
}

# tool_has_vendored_assets TOOL — true when that tool declares vendored assets.
tool_has_vendored_assets() {
  declare -p "${1}_asset_up" >/dev/null 2>&1
}

# print_managed_paths — repo-relative paths nfb writes; consumed by nup.sh so
# the staging list stays single-sourced with the tool table above.
print_managed_paths() {
  local tool
  printf '%s\n' "$pins_file"
  for tool in "${all_tools[@]}"; do
    if tool_has_vendored_assets "$tool"; then
      local -n dests="${tool}_asset_dest"
      printf '%s\n' "${dests[@]}"
    fi
  done
}

if [ "$list_paths" -eq 1 ]; then
  print_managed_paths
  exit 0
fi

# fetch_vendored_assets TOOL TAG — fetch + validate each vendored asset into the
# scratch dir, appending the paths to the global tmp_assets. Nothing in the repo
# is written here, so a failure leaves the tool's bump wholly unwritten.
fetch_vendored_assets() {
  local -n ups="$1_asset_up" guards="$1_asset_guard"
  local tool="$1" tag="$2" i tmp
  for i in "${!ups[@]}"; do
    tmp="$(mktemp "$tmpdir/nfb.XXXXXX")"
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

# semver_lt A B — true when A is strictly older than B, by dotted-numeric
# comparison. `sort -V` is what knows that 0.1.9 < 0.1.23.
semver_lt() {
  [ "$1" != "$2" ] && [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -1)" = "$1" ]
}

# ---- release-source seam ----
#
# Two operations, one per source kind. Everything else in this file is
# source-agnostic: a new source is these two functions plus a line in the tables
# above. Both set globals rather than echoing, because the engine needs several
# fields per call.
#
#   source_fetch_latest TOOL
#     -> rel_json, rel_tag, rel_version; returns 1 (NON-FATAL, the caller
#        reports and moves on) on a network error or a version/tag that is not
#        X.Y.Z — one unreachable upstream must not stop the other three bumps.
#
#   source_resolve_asset TOOL
#     -> asset_url, asset_sri, asset_core_min, asset_vscode_version; EXITS 1 via
#        fail() on anything it cannot prove, and only after that may the engine
#        write.
#
# Asset hashing rule (one prefetch, always): a digest the source publishes is
# converted and, on x86_64-linux, checked against ONE download; a source with no
# digest downloads ONCE to produce the hash and is not then compared against
# itself.

source_fetch_latest() {
  local tool="$1" api
  rel_json="" rel_tag="" rel_version=""
  case "${source_kind[$tool]}" in
    manifest)
      rel_json="$(wget -qO- --timeout=30 --tries=2 \
        "https://releases.herdr.dev/${manifest_kind[$tool]}/latest.json")" || {
        printf '!! %s: release manifest request failed\n' "$tool" >&2
        return 1
      }
      rel_version="$(jq -er '.version' <<<"$rel_json" 2>/dev/null)" || {
        printf '!! %s: manifest carries no version\n' "$tool" >&2
        return 1
      }
      [[ $rel_version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || {
        printf '!! %s: manifest version %s is not X.Y.Z\n' "$tool" "$rel_version" >&2
        return 1
      }
      # Only used to address vendored assets, which manifest tools do not have.
      rel_tag="v${rel_version}"
      ;;
    github)
      api="https://api.github.com/repos/${slug[$tool]}/releases/latest"
      rel_json="$(wget -qO- --timeout=30 --tries=2 "$api")" || {
        printf '!! %s: GitHub API request failed (%s)\n' "$tool" "$api" >&2
        return 1
      }
      rel_tag="$(jq -er '.tag_name' <<<"$rel_json" 2>/dev/null)" || {
        printf '!! %s: release JSON carries no tag_name\n' "$tool" >&2
        return 1
      }
      # The tag is what the pin records and `nfb`'s own output shows; anything
      # but vX.Y.Z is not a release this repo understands.
      [[ $rel_tag =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] || {
        printf '!! %s: release tag %s is not vX.Y.Z\n' "$tool" "$rel_tag" >&2
        return 1
      }
      rel_version="${rel_tag#v}"
      ;;
    agy-cli)
      api="https://storage.googleapis.com/antigravity-public/antigravity-cli"
      rel_version="$(wget -qO- --timeout=30 --tries=2 "${api}/latest" | tr -d '[:space:]')" || {
        printf '!! %s: latest version request failed\n' "$tool" >&2
        return 1
      }
      [[ $rel_version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || {
        printf '!! %s: latest version %s is not X.Y.Z\n' "$tool" "$rel_version" >&2
        return 1
      }
      rel_json="$(wget -qO- --timeout=30 --tries=2 "${api}/${rel_version}/manifest.json")" || {
        printf '!! %s: manifest request failed (%s)\n' "$tool" "$rel_version" >&2
        return 1
      }
      rel_tag="v${rel_version}"
      ;;
    agy-hub)
      api="https://antigravity-hub-auto-updater-974169037036.us-central1.run.app/manifest/latest-x64-linux.yml"
      rel_json="$(wget -qO- --timeout=30 --tries=2 "$api")" || {
        printf '!! %s: release manifest request failed\n' "$tool" >&2
        return 1
      }
      rel_version="$(awk '/^version:[[:space:]]*/ {print $2; exit}' <<<"$rel_json" | tr -d '\r')"
      [[ $rel_version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || {
        printf '!! %s: manifest version %s is not X.Y.Z\n' "$tool" "$rel_version" >&2
        return 1
      }
      rel_tag="v${rel_version}"
      ;;
    agy-ide)
      api="https://antigravity-ide-auto-updater-974169037036.us-central1.run.app/api/update/linux-x64/stable/latest"
      rel_json="$(wget -qO- --timeout=30 --tries=2 "$api")" || {
        printf '!! %s: update API request failed\n' "$tool" >&2
        return 1
      }
      rel_version="$(jq -er '.url' <<<"$rel_json" 2>/dev/null |
        sed -nE 's|.*/antigravity/stable/([0-9]+\.[0-9]+\.[0-9]+)-[0-9]+/.*|\1|p')" || {
        printf '!! %s: update JSON carries no url\n' "$tool" >&2
        return 1
      }
      [[ $rel_version =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || {
        printf '!! %s: could not parse X.Y.Z version from update url\n' "$tool" >&2
        return 1
      }
      rel_tag="v${rel_version}"
      ;;
  esac
}

source_resolve_asset() {
  local tool="$1" name hex fetched appimg_url build_id
  asset_url="" asset_sri="" asset_core_min="" asset_vscode_version=""
  case "${source_kind[$tool]}" in
    manifest)
      # The manifest is the only corroboration a vendor-hosted asset has, so on
      # a host that can build x86_64-linux the published hash is checked against
      # the bytes. Elsewhere the manifest hash IS the pin (the Mac builds nothing).
      asset_url="$(jq -er '.targets."linux-x86_64".url' <<<"$rel_json")" ||
        fail "$tool: manifest has no linux-x86_64 target — nothing written"
      hex="$(jq -er '.targets."linux-x86_64".sha256' <<<"$rel_json")" ||
        fail "$tool: manifest has no linux-x86_64 sha256 — nothing written"
      asset_sri="$(nix hash convert --hash-algo sha256 --from base16 --to sri "$hex")" ||
        fail "$tool: cannot convert the manifest hash — nothing written"
      if [ -n "$host_system" ]; then
        fetched="$(prefetch_sri "$asset_url")" ||
          fail "$tool: cannot fetch ${asset_url} — nothing written"
        [ "$fetched" = "$asset_sri" ] ||
          fail "$tool: manifest hash ${asset_sri} != downloaded ${fetched} — nothing written"
        printf '   x86_64-linux: verified against the downloaded asset\n'
      fi
      # `// empty` makes an absent core_min read as the no-constraint case; a
      # malformed manifest is not silently treated that way (jq -e fails).
      asset_core_min="$(jq -r '.core_min // empty' <<<"$rel_json")"
      ;;
    github)
      name="${asset[$tool]}"
      if [ -z "$(jq -r --arg n "$name" '[.assets[]|select(.name==$n)][0].name // empty' <<<"$rel_json")" ]; then
        fail "$tool: asset ${name} missing from ${rel_tag} — nothing written"
      fi
      asset_url="https://github.com/${slug[$tool]}/releases/download/${rel_tag}/${name}"
      hex="$(jq -r --arg n "$name" '[.assets[]|select(.name==$n)][0].digest // empty' <<<"$rel_json")"
      if [ -n "$hex" ]; then
        asset_sri="$(nix hash convert --hash-algo sha256 --from base16 --to sri "${hex#sha256:}")" ||
          fail "$tool: cannot convert the ${name} digest — nothing written"
        if [ -n "$host_system" ]; then
          fetched="$(prefetch_sri "$asset_url")" ||
            fail "$tool: cannot fetch ${asset_url} — nothing written"
          [ "$fetched" = "$asset_sri" ] ||
            fail "$tool: ${name} digest ${asset_sri} != downloaded ${fetched} — nothing written"
          printf '   x86_64-linux: verified against the downloaded asset\n'
        fi
      else
        # No upstream digest: this one download IS the hash. Fetching again to
        # compare it with itself would prove nothing and cost the whole asset.
        printf '   no digest for %s; downloading to hash\n' "$name"
        asset_sri="$(prefetch_sri "$asset_url")" ||
          fail "$tool: cannot fetch ${asset_url} — nothing written"
      fi
      ;;
    agy-cli)
      asset_url="$(jq -er '.platforms."linux-x64".url' <<<"$rel_json")" ||
        fail "$tool: manifest has no linux-x64 url — nothing written"
      hex="$(jq -er '.platforms."linux-x64".sha512' <<<"$rel_json")" ||
        fail "$tool: manifest has no linux-x64 sha512 — nothing written"
      asset_sri="$(nix hash convert --hash-algo sha512 --from base16 --to sri "$hex")" ||
        fail "$tool: cannot convert the manifest sha512 — nothing written"
      if [ -n "$host_system" ]; then
        fetched="$(prefetch_sri "$asset_url" sha512)" ||
          fail "$tool: cannot fetch ${asset_url} — nothing written"
        [ "$fetched" = "$asset_sri" ] ||
          fail "$tool: manifest hash ${asset_sri} != downloaded ${fetched} — nothing written"
        printf '   x86_64-linux: verified against the downloaded asset\n'
      fi
      ;;
    agy-hub)
      appimg_url="$(awk '/url:[[:space:]]*/ {print $NF; exit}' <<<"$rel_json" | tr -d '\r')"
      build_id="$(cut -d/ -f6 <<<"$appimg_url" | cut -d- -f2)"
      [[ $build_id =~ ^[0-9]+$ ]] ||
        fail "$tool: could not parse numeric buildId from ${appimg_url} — nothing written"
      asset_url="https://storage.googleapis.com/antigravity-public/antigravity-hub/${rel_version}-${build_id}/linux-x64/Antigravity.tar.gz"
      # The manifest sha512 covers the AppImage, not the tarball nixpkgs unpacks.
      printf '   no tarball digest for Antigravity.tar.gz; downloading to hash\n'
      asset_sri="$(prefetch_sri "$asset_url" sha256)" ||
        fail "$tool: cannot fetch ${asset_url} — nothing written"
      ;;
    agy-ide)
      asset_url="$(jq -er '.url' <<<"$rel_json" | sed 's/ /%20/g')" ||
        fail "$tool: update JSON has no url — nothing written"
      hex="$(jq -er '.sha256hash' <<<"$rel_json")" ||
        fail "$tool: update JSON has no sha256hash — nothing written"
      asset_sri="$(nix hash convert --hash-algo sha256 --from base16 --to sri "$hex")" ||
        fail "$tool: cannot convert the update sha256hash — nothing written"
      asset_vscode_version="$(jq -er '.productVersion' <<<"$rel_json")" ||
        fail "$tool: update JSON has no productVersion — nothing written"
      if [ -n "$host_system" ]; then
        fetched="$(prefetch_sri "$asset_url" sha256 antigravity-ide.tar.gz)" ||
          fail "$tool: cannot fetch ${asset_url} — nothing written"
        [ "$fetched" = "$asset_sri" ] ||
          fail "$tool: update hash ${asset_sri} != downloaded ${fetched} — nothing written"
        printf '   x86_64-linux: verified against the downloaded asset\n'
      fi
      ;;
  esac
}

# ---- the engine ----

# bump_tool TOOL — report, confirm, verify, then write one tool's pin. Nothing
# is written before every check for that tool has passed.
bump_tool() {
  local tool="$1" cur new reply pinned_core core_min tmp_pins
  cur="$(jq -r --arg t "$tool" '.[$t].version' "$pins_file")"

  if ! source_fetch_latest "$tool"; then
    failed=1
    return 0
  fi
  new="$rel_version"

  # String comparison, not semver ordering: unequal is offered, equal is current.
  # The prompt shows both values, so a retracted/odd tag is visible there.
  if [ "$new" = "$cur" ]; then
    printf '%s: v%s (current)\n' "$tool" "$new"
    return 0
  fi
  if [ ! -t 0 ]; then
    printf '%s: %s -> %s available (not applied: no TTY)\n' "$tool" "$cur" "$new"
    return 0
  fi
  printf 'bump %s %s -> %s ? [y/N] ' "$tool" "$cur" "$new"
  read -r reply || reply=""
  case "$reply" in
    [yY]*) ;;
    *)
      printf '%s: skipped\n' "$tool"
      return 0
      ;;
  esac

  # The app refuses a core older than its `core_min` (its setup screen would ask
  # to install one), so a bump that would create that pair is refused here —
  # before the download, since the manifest already carries the constraint.
  if [ "$tool" = herdr-app ]; then
    core_min="$(jq -r '.core_min // empty' <<<"$rel_json")"
    if [ -n "$core_min" ]; then
      pinned_core="$(jq -r '."herdr-core".version' "$pins_file")"
      if semver_lt "$pinned_core" "$core_min"; then
        fail "$tool: v${new} needs herdr-core >= ${core_min}, but the pin holds ${pinned_core} — bump herdr-core first, nothing written"
      fi
    fi
  fi

  # Resolved BEFORE the write: an unreachable asset or an unusable manifest must
  # leave the pin table untouched.
  source_resolve_asset "$tool"

  # Vendored assets fetched and guard-checked into the scratch dir, still before
  # any write, so a bad upstream file cannot leave a pin pointing at nothing.
  tmp_assets=()
  if tool_has_vendored_assets "$tool"; then
    fetch_vendored_assets "$tool" "$rel_tag"
  fi

  tmp_pins="$(mktemp "$tmpdir/nfb.XXXXXX")"
  jq --indent 2 \
    --arg t "$tool" --arg v "$new" --arg u "$asset_url" --arg x "$asset_sri" \
    --arg m "$asset_core_min" --arg vv "$asset_vscode_version" \
    '.[$t].version = $v
     | .[$t].url = $u
     | .[$t]["x86_64-linux"] = $x
     | (if $t == "herdr-app"
        then (if $m == "" then del(.[$t].core_min) else .[$t].core_min = $m end)
        else . end)
     | (if $t == "antigravity-ide"
        then (if $vv == "" then del(.[$t].vscodeVersion) else .[$t].vscodeVersion = $vv end)
        else . end)' \
    "$pins_file" >"$tmp_pins"
  mv "$tmp_pins" "$pins_file"

  if tool_has_vendored_assets "$tool"; then
    write_vendored_assets "$tool"
  fi

  printf 'nfb: %s %s -> %s applied (pin file only)\n' "$tool" "$cur" "$new"
  git status --short
  if [ "$tool" = herdr ]; then
    printf '!! manual: npx skills add herdrdev/herdr --skill herdr -g   (the herdr skill is npx-managed, not vendored)\n'
  elif [ "$tool" = herdr-nvim ]; then
    printf '!! manual: after rebuild, run herdr-nvim-setup with herdr-app open to refresh the installed mods\n'
  fi
}

failed=0

for tool in "${all_tools[@]}"; do
  bump_tool "$tool"
done

# A move is reported by verify.sh's host evaluation against `verified`; nothing
# is recorded in the repo.
printf 'next: git diff -> ./scripts/verify.sh -> nrp -> PR per doc/workflow.md\n'
exit "$failed"
