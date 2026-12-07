# omp (oh-my-pi) — the coding agent

omp ([github:can1357/oh-my-pi](https://github.com/can1357/oh-my-pi)) is a coding
agent — a fork of Mario Zechner's Pi with an expanded tool surface (LSP wired in,
DAP debugging, subagents, web search). It was adopted through the
[adoption ladder](adopting-tools.md) and is dev-gated like herdr.

The benchmark harness (`~/code/agent-bench`, own PRD; same tasks × same models)
compares agents on the installed, pinned binaries — never `nix run …main`, which
would let a release change the harness under recorded results.

## Ownership: Nix-managed vs manual/stateful

[modules/home/omp.nix](../modules/home/omp.nix) wraps its whole body in
`lib.mkIf osConfig.local.dev.enable`; `hplaptop` (dev off) evaluates it to the
empty config. The flake input is threaded via `home-manager.extraSpecialArgs` —
the threading shape [adopting-tools.md](adopting-tools.md) step 2 requires when
the *package* comes from a flake input (herdr, a locally built FOD, needs none).

| artifact | owned by | how it gets there |
|---|---|---|
| omp binary | Nix | `omp` flake input (tag-pinned, `programs.omp.package` → [omp-prebuilt.nix](../modules/home/omp-prebuilt.nix)); version + both hashes from the `omp` entry in [tool-pins.json](../modules/home/tool-pins.json) |
| `~/.omp/agent/config.yml` | **Nix-declared, writable copy** | upstream HM module: `programs.omp.settings`; re-imposed on every `home-manager switch` |
| `~/.omp/agent/mcp.json` | Nix | `home.file` in [omp.nix](../modules/home/omp.nix), store symlink |
| `~/.omp/agent/AGENTS.md` (global agent rules) | Nix | `home.file` in omp.nix, store symlink from [config/agents/AGENTS.md](../config/agents/AGENTS.md) |
| herdr extension (`~/.omp/agent/extensions/herdr-omp-agent-state.ts`) | Nix | vendored asset, deployed by [herdr.nix](../modules/home/herdr.nix) — see [herdr.md](herdr.md) |
| zsh completions | Nix | cached generator in omp.nix (regenerates when the binary is newer than the cache) |
| **ollama.com API key** | **manual, per host** | first-run wizard or `/login ollama-cloud` → `~/.omp/agent/agent.db` |
| z.ai coding-plan API key | Nix (sops-provisioned) | `~/.omp/agent/models.yml` store symlink in [omp.nix](../modules/home/omp.nix), pinning `providers.zai.apiKey` to `/run/secrets/ZAI_API_KEY` ([secrets.md](secrets.md)) |
| sessions, logs, caches | stateful | `~/.omp/agent/sessions`, `~/.omp/logs`, `~/.omp/cache` — Nix-ignorable |

## What Nix declares

**omp rewrites its own `config.yml` at runtime** (`/settings`, `/model` role
persistence, onboarding completion — flock + atomic rewrite), so the upstream
module deploys a *writable copy* and re-imposes the declared `programs.omp.settings`
on every switch: a runtime edit survives until the next `home-manager switch`,
then loses to the declaration. **Anything not declared in
[omp.nix](../modules/home/omp.nix) is silently lost at the next rebuild** — extend
that block rather than re-picking at runtime. The declared keys and their reasons
are commented there; two consequences worth stating here:

- `models.yml` is override-only — it pins the zai key (next section) and adds
  no model catalog. omp still discovers ollama implicitly (`/api/tags` +
  `/api/show`), so per-tag context windows and capabilities come from the
  daemon — there is no client-side model catalog to maintain.
- Nix ownership is safe by upstream guard, not by an absent updater:
  `resolveUpdateMethod` classifies any `/nix/store` path as `"nix"` and `omp
  update` then exits with "This installation is managed by Nix and cannot update
  itself."

## The API keys: zai declarative, ollama manual

omp holds two provider credentials with different ownership:

- **zai (declarative, tier 1).** The coding-plan key is provisioned by
  sops-nix to `/run/secrets/ZAI_API_KEY` on dev hosts ([secrets.md](secrets.md));
  the HM-managed `models.yml` ([omp.nix](../modules/home/omp.nix)) pins
  `providers.zai.apiKey` to it with omp's `!` syntax (run the command, take
  trimmed stdout), so the value never lands in a repo file. A models.yml key
  outranks a stored login, so nothing interactive is needed: a fresh dev host
  picks the key up on first `omp` start, and a stored `agent.db` zai row (from
  the pre-sops era) is only a redundant fallback — `omp logout zai` removes it
  along with its stale-key-on-rotation risk.
- **ollama.com (manual, like `ollama signin`).** Not declarable — it is the
  account's API-key form (create at ollama.com/settings/keys, free tier), pasted
  once per dev host into omp's auth store (`agent.db`, SQLite, app-local). This
  mirrors the daemon's own `ollama signin`: the cloud model is reached through
  the local daemon (keyless from the agent's perspective), but omp's *search*
  provider needs the key directly. `agent.db` is outside Nix's reach and
  survives rebuilds and GC. A fresh host needs: rebuild (binary + routing) →
  run `omp` → paste the key when asked (or `/login` → ollama-cloud); the wizard
  is otherwise suppressed. Tier 2: re-run after a reinstall
  ([secrets.md](secrets.md)).

## MCP servers

The two MCP servers (nixos, context7) are declared once, in
`~/.omp/agent/mcp.json` (Claude-style `${VAR}`, `home.file` store symlink —
[omp.nix](../modules/home/omp.nix)). The context7 auth chain: sops-nix puts
the key in `/run/secrets` (dev hosts only — [secrets.md](secrets.md)), the
guarded [shell.nix](../modules/home/shell.nix) export feeds the environment,
and the empty-var fallback yields context7's anonymous mode instead of a
broken request.

## The subscription door

omp can reach Google by three provider ids, and only one of them spends the flat
Google AI Pro plan:

| provider id | credential | is it the subscription? |
|---|---|---|
| `antigravity-cli` | spawns `agy acp` on the Google sign-in | **yes — the only one** |
| `google` | `GEMINI_API_KEY` (AI Studio) | no, separate billing |
| `google-vertex` | GCP ADC | no, separate billing |

[omp.nix](../modules/home/omp.nix) therefore declares `disabledProviders =
[ "antigravity-cli" ]` and *nothing else*. The two legacy ids
(`google-gemini-cli`, `google-antigravity`) are retired in this build, so listing
them buys nothing; `google` and `google-vertex` stay available and unconfigured.

**One list, two config layers, two environment layers.** `disabledProviders` is
an array, so it *replaces* per layer rather than merging: a project
`.omp/config.yml` declaring its own list wipes the global entries. So the same
list is also written to `~/.omp/agent/no-subscription.yml` and exported as
`PI_CONFIG_FILES`; an overlay loads *after* the project layer and re-asserts.
Measured: a project whose config set `disabledProviders: []` still lost `zai` to
the overlay, and an explicit `--model zai/…` then failed with
`Provider "zai" is disabled`. (Tested with `zai` on purpose — probing
`antigravity-cli` would risk omp spawning `agy acp` if the assumption were wrong.)

The variable must reach the process wherever omp starts, and **no single layer
does that** — measured 2026-12-07:

| declaration | lands in | reaches |
|---|---|---|
| `systemd.user.sessionVariables` | `~/.config/environment.d/` | the user **manager**, hence herdr's unit and its panes — not an interactive shell |
| `home.sessionVariables` | `hm-session-vars.sh` (sourced by `.zshenv`) | login and interactive shells — not a service the manager starts |

Declaring only the first left `PI_CONFIG_FILES` unset in both `bash -lc` and
`zsh -ic`, and a plain `omp` in a terminal fell back to the global config alone:

```console
$ (cd /tmp/door && omp -p hi --model antigravity-cli/gemini-4-carbon)   # project: disabledProviders: [zai]
Working...                                                             # door OPEN — no overlay
$ PI_CONFIG_FILES=~/.omp/agent/no-subscription.yml (same command)
Provider "antigravity-cli" is disabled. …                              # door shut
```

Because `disabledProviders` replaces per layer, the project's `[zai]` list wiped
layer one (`[antigravity-cli]`) and opened the door whenever the overlay was
absent. Declaring both session-variable layers from one `overlayPath` binding in
[omp.nix](../modules/home/omp.nix) closes that gap so shells and manager-started
services cannot disagree.

**A new session variable needs a new login.** `hm-session-vars.sh` guards itself
with `__HM_SESS_VARS_SOURCED` and *returns early* on the second source — and that
flag leaks out of the login session into niri and the systemd user manager
(measured: both carry `__HM_SESS_VARS_SOURCED=1` before the variable existed). So
after a switch that ADDS a variable, `exec zsh` and a fresh terminal both inherit
the flag, skip the file, and show it unset; `systemctl --user import-environment`
does not help either. Log out and back in (or reboot) once. This affects every
Home Manager session variable, not just this one — `CONTEXT7_API_KEY` escaped it
only because [shell.nix](../modules/home/shell.nix) exports that one
unconditionally in `initContent`.

**`enabledModels` is not a gate.** It is a Ctrl+P cycling list. A
`[zai/*, ollama/*]` value still offered every Google model and still made a live
Google call. Only `disabledProviders` closes the door, and disabled providers are
excluded from `getAvailable()` — so they cannot be reached as a role default, a
retry fallback, or the cheapest-vision fallback (that last one is automatic and
unannounced).

**What this does not buy.** `omp --config x.yml` still beats the overlay.
Unsetting `PI_CONFIG_FILES` re-opens the door, and deleting the file is a hard
error for every omp launch, so that path fails loudly rather than silently. The
durable guarantee is upstream of all of it: **omp never holds an Antigravity
credential** — no `agy` login, no token for that provider in `agent.db`. The
denylist is the second line of defence, not the first.

To add a provider back, edit `deniedProviders` in the module and switch — the
overlay is generated from the same `let` value, so the two layers cannot drift.

## herdr integration

The omp extension is vendored byte-for-byte from herdr's
source tree and deployed by [herdr.nix](../modules/home/herdr.nix) — keeping
the herdr↔agent coupling greppable in one place, re-fetched from the same
release tag as the binary by the checklist in [herdr.md](herdr.md). Verify
with `herdr integration status` (expect `omp: current`).

## Update checklist (per omp tag bump)

**`nfb`** (`scripts/nfb.sh`, alias in [shell.nix](../modules/home/shell.nix)) does
the mechanical half: it checks upstream's latest release, asks before writing, then
updates the version + both hashes in
[tool-pins.json](../modules/home/tool-pins.json), the `?ref=` in
[flake.nix](../flake.nix) and the lock entry for the `omp` input — so the pin and
the binary can no longer disagree. Hashes come from the release's own SHA256
digest, cross-checked against a download of this host's asset. The `?ref=` must
stay a literal Nix string (a computed input URL is rejected by the flake parser),
which is why the pin file cannot feed `inputs.*.url` — see the comment on the input.

1. `nfb`, answer `y` for omp. The HM module and its settings are written for the
   pinned version's compiled-in `CURRENT_SETUP_VERSION`, so the pin bump and the
   settings move together.
2. `git diff` — `tool-pins.json` (three fields) + `flake.nix` + `flake.lock`,
   nothing else.
3. `git add` everything, `./scripts/check-hosts.sh`: expect the dev hosts to move,
   `hplaptop` byte-identical (dev-gated). `nfb` re-records
   `scripts/drvpath-baseline` itself, so the gate passes without a manual
   `--update-baseline`.
4. **No compile happens** — CI substitutes the ~263 MiB prebuilt, so a FOD failure
   here means the hash or URL is wrong, not a build issue.
5. `nrp`, rebuild, then `omp --version` on the host to confirm the binary moved
   with the pin.
6. PR → CI → squash merge per [workflow.md](workflow.md).

## Gotchas

- **Never ELF-patch the binary** (`autoPatchelfHook`, `strip`, `patchelf`): omp is
  a Bun standalone executable that finds its embedded payload via absolute trailer
  offsets, so patching shifts the section table and silently degrades the binary
  into a plain `bun` runtime (`omp --version` then prints the Bun runtime's version
  instead of omp's). The derivation sets
  `dontStrip`/`dontPatchELF` and documents this. It depends on nix-ld (dev-gated)
  for its `/lib64` loader — stock NixOS without the dev seam would not run it.
- **The binary is upstream's prebuilt release, not a source build**
  ([omp-prebuilt.nix](../modules/home/omp-prebuilt.nix) says why): no cache carries
  omp, the from-source build measured **31 min on a fast CI runner**, and it would
  re-trigger on every `nfu` that moves `nixpkgs-unstable` — an unbounded recurring
  cost. The trade, accepted and named: the trust boundary widens from omp's build
  recipe to upstream's release CI (hash-pinned, nobody re-derives). Fallback is one
  line — `package = omp.packages.${pkgs.stdenv.hostPlatform.system}.default;` — and
  it builds its toolchain deps locally, because **no substituter is trusted for
  it** ([common.nix](../modules/nixos/common.nix): omp advertises nix-community's
  cache via `nixConfig`, but that is only a prompt, and machine-level trust would
  cover every store path on every host for a cache nothing here consumes).
- **Lockfile cost, accepted**: omp's inputs add `bun2nix`, `nix-bun` and
  `oxalica/rust-overlay`. `omp.inputs.nixpkgs.follows = "nixpkgs-unstable"` keeps a
  second nixpkgs out of the lock, and `omp.inputs.nixpkgs-darwin-x64.follows =
  "nixpkgs"` avoids a third for a platform no host here is on.
- **Where settings live**: `~/.omp/agent/config.yml` (main, HM-owned writable
  copy), `<cwd>/.omp/config.yml` (project overrides), `models.yml` (HM-owned
  store symlink, provider key pins), `agent.db` (credentials,
  usage counters, MCP OAuth), `mcp.json`, logs under `~/.omp/logs`. `omp config
  path` prints the active agent dir; `PI_CODING_AGENT_DIR` relocates it (herdr's
  omp integration honors the same variable).
- The omp `browser` tool (Chromium automation) is unwired — its browser daemon
  needs `PUPPETEER_EXECUTABLE_PATH` pointed at a real Chromium, since the bundled
  Puppeteer download cannot work on NixOS. Search does not need it. Wiring Brave in
  is an open trial item.
- `nix run github:can1357/oh-my-pi` is **ephemeral** — no GC root, swept by
  `ngca`; the installed binary from the module is the permanent path.
- Skills: `~/.agents/skills/` loads by default — omp treats `.agents/skills` as
  its canonical location, zero config.

## See also

- [doc/herdr.md](herdr.md) — the herdr adoption (same flake pattern); owns the omp
  extension asset
- [doc/adopting-tools.md](adopting-tools.md) — the ladder this followed
- [doc/workflow.md](workflow.md) — rebuild aliases, release cycle
- upstream docs: [omp.sh/docs](https://omp.sh/docs)
