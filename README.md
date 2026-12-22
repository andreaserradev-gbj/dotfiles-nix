# dotfiles-nix

![dotfiles-nix — one flake, two machines](assets/social-preview.png)

> **Public for learning purposes only.** This is my personal machine
> configuration, published so others can read, compare ideas, or fork it for
> their own setup. It is **not** a community project: Issues, Discussions,
> the Wiki, and Projects are disabled, and **PRs will not be accepted** — I
> don't review them, because every commit here is verified against my own
> machines first: the laptop pulls updates from a `verified` branch that CI
> advances only after a green build. If something here helped you, fork it —
> the [license is MIT](#license) and stripping it to your machines is the
> intended use. See [Forking](#forking) for the files to edit first.

Personal NixOS configuration for **two machines built from one flake** — an
x86_64 desktop and an x86_64 laptop for a non-technical user. One command
rebuilds the system and my `$HOME` on either host with a checkout of this
repo:

```sh
sudo nixos-rebuild switch --flake .
```

**No host attribute.** `nixos-rebuild` derives it from `networking.hostName`, so
the same command is correct on every host and there is nothing per-host to
remember or mistype.

## The hosts

| attr       | directory           | architecture    | machine                 | console                      |
| ---------- | ------------------- | --------------- | ----------------------- | ---------------------------- |
| `geekom`   | `hosts/geekom/`     | `x86_64-linux`  | GEEKOM A9 Max mini PC   | niri + Noctalia via greetd/noctalia-greeter (one session) |
| `hplaptop` | `hosts/hplaptop/`   | `x86_64-linux`  | HP laptop (Intel i5)    | vanilla GNOME on GDM         |

> **The flake attr is the hostname.** `bootstrap.sh` maps `<host>` to
> `hosts/<host>/`, and both names match `networking.hostName`, which is what the
> no-attr rebuild resolves against.

## The model

macOS is where the repo is edited and stays imperative (always-latest apps,
browser, mail); it builds no host, only the `devShells`/`formatter` outputs.
`geekom` is a real desktop that gets sat at, so it runs the niri + Noctalia
session and a browser. `hplaptop` is maintained on-site and updated by a single
alias.

Everything lives in a single flake with two layers folded together:

- **System layer** — `modules/nixos/` shared by every host, plus
  `hosts/<host>/default.nix` and `hosts/<host>/hardware-configuration.nix`
- **Home layer** — Home Manager, wired in as a NixOS module (not a standalone
  `home-manager switch`), so one `nixos-rebuild` builds both.

The split is the whole point of the multi-host layout: anything under
`modules/` is shared, so a change there can move more than one host at once (a
module behind the dev gate leaves `hplaptop`, dev off, alone); anything under
`hosts/` moves one. `scripts/check-hosts.sh` is how you find out which you just
did.

## Layout

```
flake.nix              nixosConfigurations.geekom + .hplaptop (both x86_64-linux)
user.nix               personal identity per host, plus the repo URL `nrb` updates from
home.nix               Home Manager entrypoint — imports modules/home/
hosts/geekom/          the x86_64 mini PC
hosts/hplaptop/        the x86_64 HP laptop (non-technical user, no dev tooling)
  default.nix            hostName, stateVersion, hardware, display stack
  hardware-configuration.nix   by-label mounts, initrd modules
  disk-config.nix        disko layout — read by bootstrap.sh only, never imported
modules/nixos/         system layer, shared by every host
  common.nix             users, shell, system packages
modules/home/          one module per tool (zsh, git, neovim, …) — Nix modules, pins in tool-pins.json
  maintenance.nix        `nrb`/`ngca` aliases for non-dev hosts (no `nh`)
features/              the feature registry — where each feature lives, by name
  registry.nix           plain attrset of paths; a path adds no level to the import graph
  registry-check.nix     fails when a registered feature is named by no consumer
  registry-check-lib.nix the pure scanner behind it; -test.nix pins the scanner's behaviour
  sops-check.nix         fails when a declared sops.secrets key is absent or plaintext
  <name>/nixos.nix       docker, gaming, dev, loopback-rebuild — one seam each
  desktop/               nixos.nix, home.nix, gtk.nix — the desktop feature
  niri/                  nixos.nix, home.nix, mime.nix — the niri session (host-imported)
config/<tool>/…        verbatim assets referenced by the modules (nvim tree,
                       bat theme, fastfetch, zellij, niri session script) — 100% non-Nix
doc/                   the documentation set — see the index below
  dendritic-pattern.md  features and `local.*` seams, the feature registry, and the import-order property
scripts/check-hosts.sh the multi-host gate AND CI's build matrix: every host vs `origin/verified`,
                       `--expect-unchanged <host>` to guard one, `--matrix-file` for the build set
scripts/verify.sh      the static gate (format, lint, shell + Python tests, pure-Nix checkers,
                       host evaluation) — what CI runs and `nfc` calls
scripts/nfb.sh         bump the pinned tools (version, url, hash) in modules/home/tool-pins.json
scripts/nup.sh         one-shot update preview: nfu -> nfb -> stage update files -> nrp -> copy commit msg
scripts/pre-commit     git hook: `nixfmt --check` on staged .nix — self-installed by .envrc
statix.toml            statix (Nix linter) config — applies in CI and devShell
templates/devshell/    per-project dev shell template
templates/python-devshell/  per-project Python dev shell template (uv)
AGENTS.md              orientation for AI agents working in this repo
bootstrap.sh           one-command install of any host, from a live ISO
```

> **`features/desktop/nixos.nix` is imported by every host, not just `geekom`.**
> It defines the `local.desktop` option as well as consuming it, so every host
> has to see it in order to leave it switched off. A host that cannot see an
> option cannot set it to `false`.

> **`local.desktop.session` selects the login session.** `"gnome"` (default)
> keeps GDM + GNOME — hplaptop's unchanged setup; `"niri"` drops the X server,
> GDM and GNOME for a greetd → noctalia-greeter login with Noctalia (geekom).
> The session-specific reasoning lives in `features/desktop/nixos.nix` (GNOME)
> and `features/niri/nixos.nix` (niri).

## Documentation index

| document                       | what it covers                                            |
| ------------------------------ | --------------------------------------------------------- |
| [doc/bare-metal-geekom.md](doc/bare-metal-geekom.md) | The full bare-metal runbook: firmware, wifi, Bluetooth, suspend |
| [doc/bare-metal-hplaptop.md](doc/bare-metal-hplaptop.md) | The hplaptop delta: design constraints, suspend, updates via `nrb` |
| [doc/workflow.md](doc/workflow.md)                 | Rebuild aliases, which command from where, release upgrades, `/etc/nixos` cleanup |
| [doc/secrets.md](doc/secrets.md)                   | sops-nix: storage model, edit/rotate/rekey workflow, trust boundary, credential tiers |
| [doc/dev-environments.md](doc/dev-environments.md) | Per-project dev shells: the `devshell` template, direnv, SSH port forwards |
| [doc/adopting-tools.md](doc/adopting-tools.md)     | Trying a new tool and promoting it into the flake: triage, trial, promotion |
| [doc/niri-session.md](doc/niri-session.md)         | geekom's only session: greetd → noctalia-greeter with Noctalia, recovery, why not sway/Hyprland, gotchas |
| [doc/local-llm.md](doc/local-llm.md)               | Local LLM inference on geekom: hardware budget, tuning decisions, measured baselines, future-model protocol |
| [doc/machine-optimization.md](doc/machine-optimization.md) | Measured geekom tuning record: before/after benchmarks and keep/reject verdicts for `#1`–`#7`, ephemeral commands |
| [doc/herdr.md](doc/herdr.md)                       | herdr (agent workspace manager): zellij coexistence, what Nix owns, tag-bump checklist (`nfb`), keymap and state gotchas |
| [doc/omp.md](doc/omp.md)                           | omp / oh-my-pi (coding agent): Nix-owned vs stateful, MCP servers, per-host API key |
| [doc/herdr-app.md](doc/herdr-app.md)               | herdr-app (desktop client on herdr-core): ownership, the write-through `settings.json`, keymap, inert self-updater, manifest bumps |
| [doc/agy.md](doc/agy.md)                           | agy (Google Antigravity CLI + IDE): terms-based policy, no agent executes it, Nix vs npx ownership, unfree private set, costs |
| [doc/dendritic-pattern.md](doc/dendritic-pattern.md) | The dendritic pattern: features and `local.*` seams, the feature registry, and why the import ORDER moves `drvPath`s |
| [doc/remote-access.md](doc/remote-access.md)       | Reaching geekom over SSH: the LAN and tailnet layers, the one-time join, key scopes, why not Tailscale SSH, the phone recipe |
| [doc/troubleshooting.md](doc/troubleshooting.md)   | Gotchas that are not tied to one workflow |

## Quickstart pointers

- **Rebuild / update / roll back** → [doc/workflow.md](doc/workflow.md)
- **New machine** → [doc/bare-metal-geekom.md](doc/bare-metal-geekom.md) (hardware)
- **New tool** → [doc/adopting-tools.md](doc/adopting-tools.md)
- **Something broke** → [doc/troubleshooting.md](doc/troubleshooting.md)

## Forking

**Everything personal is not in one file.** Edit these in your fork, and commit
_before_ installing — the install walkthroughs pull the config from git:

- [`user.nix`](user.nix) — `username`, `fullName`, `email`, `timeZone`, optional
  `sshKey` (a string or a list; omit it and dev hosts get sshd with no
  authorized key — every entry needs its `from=` scope, or that key is valid from
  every address), and `repo`, the flake `nrb` updates from: leave it and your
  fork keeps pulling mine.
- `bootstrap.sh` — `REPO=`, the URL spelled out because the script runs before
  any clone exists.
- `.sops.yaml` — the age recipients. `secrets/andrea/secrets.yaml` is encrypted
  to my key and geekom's, so either add yours (`sops updatekeys`) or drop the
  secrets directory and the `sops.*` lines in `features/dev/nixos.nix`
  ([doc/secrets.md](doc/secrets.md) owns that workflow).
- `hosts/*/disk-config.nix` (the disk device) and
  `hosts/*/hardware-configuration.nix` (initrd modules, by-label mounts) —
  facts about _my_ machines, captured on them.
- `hosts/geekom/default.nix` — `local.loopbackRebuild`'s two keys are per-host
  literals; `features/loopback-rebuild/nixos.nix` says why.

## License

[MIT](LICENSE) — fork, strip, and reuse freely; see [Forking](#forking) for the
files to edit first. This repo is maintained for my own machines only — see the
notice at the top regarding contributions.
