# herdr-app — the desktop client for herdr-core

herdr-app ([releases.herdr.dev](https://releases.herdr.dev)) is the GUI client
for **herdr-core** (`hc`), the server that keeps terminals and coding agents
alive when the window closes. It is a *different program* from the herdr TUI in
[doc/herdr.md](herdr.md) — same vendor, separate server, no shared agents — and
it is dev-gated via the [adoption ladder](adopting-tools.md).

**Status: adopted on geekom only.** The gate is
`local.dev.enable && local.desktop.enable`
([modules/home/herdr-app.nix](../modules/home/herdr-app.nix)): `hplaptop` has
`desktop` but `dev` off. Herdr-app and the TUI coexist; neither manages the
other.

## Ownership: Nix-managed vs manual/stateful

| artifact | owned by | how it gets there |
|---|---|---|
| `herdr-app`, `herdr-core` (+ `hc`), `herdr-nvim` (+ `herdr-nvim-setup`) | Nix | prebuilt FODs ([herdr-app-prebuilt.nix](../modules/home/herdr-app-prebuilt.nix), [herdr-core-prebuilt.nix](../modules/home/herdr-core-prebuilt.nix), [herdr-nvim-prebuilt.nix](../modules/home/herdr-nvim-prebuilt.nix)) from [tool-pins.json](../modules/home/tool-pins.json) |
| `~/.config/herdr-app/mods/herdr-nvim{,-header}/` | **herdr-nvim-setup** | staged from the Nix-patched bundle into writable mod folders (`.cache/` must be writable for previews); run `herdr-nvim-setup` with `herdr-app` open after first install or a pin bump |
| `~/.config/herdr-app/keys.json` | Nix | `xdg.configFile` store link from the verbatim asset [config/herdr-app/keys.json](../config/herdr-app/keys.json) |
| `~/.config/herdr-app/themes/catppuccin-mocha.json` | Nix | store link from [config/herdr-app/themes/catppuccin-mocha.json](../config/herdr-app/themes/catppuccin-mocha.json) |
| `~/.config/herdr-app/mods/float-{lazygit,nvim,devdash,mdd}/` | Nix | store links, **per folder** — copies of the same code on purpose: a mod cannot import from another mod's folder |
| `~/.config/herdr-app/settings.json` | **Nix, out of store** | `mkOutOfStoreSymlink` into [config/herdr-app/settings.json](../config/herdr-app/settings.json) — see "The one file the app writes" |
| `layouts/`, `mods/.state/`, docs, sockets, `installed.json` | **the app** | written on first run and on every settings change; Nix must not own them |
| launcher entry | Nix | `xdg.desktopEntries.herdr-app` (`StartupWMClass=herdr-app`, the app's Wayland app_id) |

Never link the whole `~/.config/herdr-app` directory: the app writes docs,
shipped layouts, mod state and sockets there, and a folded directory link makes
those writes fail or land in the store.

## The one file the app writes

`settings.json` is the only file the app *writes* (zoom — via the
`app.zoom_in`/`zoom_out` keys as well as the settings screen — and anything else
in that screen). It resolves symlinks before writing
(`persist::write_atomic` → `resolve_target`), so point it at a store path and
the write either fails or replaces the link. `mkOutOfStoreSymlink` keeps the
repo file as the real target:

```
app → ~/.config/herdr-app/settings.json → store symlink → ~/dotfiles-nix/config/herdr-app/settings.json
```

A zoom change therefore appears in `git status` as a normal working-tree edit.
That is the point, not an accident: it is how the Mac's setup behaves too. Note
the value round-trips through an `f32`, so it lands as e.g.
`1.2000000476837158` rather than `1.2` — don't hand-fix it after every change.

## Why the wrapper carries `LD_LIBRARY_PATH`

The app's ELF has only `libxcb`, `libxkbcommon`, `libgcc_s`, `libm`, `libc` as
`NEEDED` (which `autoPatchelfHook` resolves), but it **dlopen**s Wayland, EGL
and Vulkan at startup. Nothing in the ELF points at those, so the RPATH alone is
not enough: without the `makeWrapper --prefix LD_LIBRARY_PATH` for `wayland`,
`vulkan-loader` and `libglvnd` it panics with
`failed to connect to Wayland compositor: The wayland library could not be
loaded`. `libvulkan.so.1` in particular is not exposed by `hardware.graphics`
alone, even where `vulkaninfo` works.

herdr-core needs none of this: it is static-PIE (no interpreter, no `NEEDED`).

## The self-updater is inert by layout

herdr-app ships an updater that looks for its release folder by checking for
`herdr-app.svg` **next to the binary** (`update::find_root`). The derivation
puts the ELF in `libexec/` and the icon only under
`share/icons/hicolor/scalable/apps/`, so the check never matches and the
updater does nothing.

**Load-bearing:** never install the SVG beside the binary. The core needs no
such trick — its path is a `/nix/store` path, which the updater already refuses.

## The keymap: Linux defaults, Mac extras, no `cmd`

`keys.json` starts from upstream's shipped Linux defaults (the `ctrl-shift` /
`alt-` family) and adds the Mac's float and tool keys:

| keys | action |
|---|---|
| `alt-e`, `alt-o`, `alt-shift-e` | `herdr-nvim`: toggle sidebar + tree, agent-files picker, reveal in tree (`alt-*` avoids niri's `Mod+O` and `Mod+Shift+E`) |
| `alt-y` | `mod.open` `float-lazygit` |
| `alt-shift-y` | `mod.open` `float-devdash` |
| `alt-shift-n` | `mod.open` `float-nvim` |
| `alt-shift-m` | `mod.open` `float-mdd` (mddog's Markdown file list; also "Markdown files" in the palette) |
| `alt-shift-f` | `terminal.open` `["xdg-open", "."]`, place `right` |
| `alt-z`, `alt-n`, `alt-d`, `alt-t`, `alt-shift-left/right` | zoom, split right/down, new tab, prev/next tab |

The Mac file's `cmd-*` block is **not** ported. On Linux `cmd` maps to Super,
and niri already owns Super (`Mod+Q`, `Mod+M`, `Mod+W`, `Mod+1..9`,
`Mod+Return`, …), so importing it would either be shadowed by the compositor or
fight it. `alt-shift-f` is the one row translated rather than copied: macOS
`open .` has no Linux equivalent, and geekom ships `xdg-open`.

The floats start the program as a helper of the focused terminal, then peek at
it over the tab; quitting the program ends the terminal and closes the peek.

## Bumping the pin

`nfb` ([scripts/nfb.sh](../scripts/nfb.sh)) owns both pins, from the release
manifests (`https://releases.herdr.dev/{app,core}/latest.json`) rather than the
GitHub API — there is no tag to rewrite in `flake.nix` and no flake input to
re-lock, so a bump touches `tool-pins.json` (version, url, hash) only.

Two things are special about this pair:

- **The core bumps first.** The app refuses to run against a core older than its
  `core_min`, so the guard compares the app's `core_min` against the core that
  would be pinned. `nfb` refuses an app bump that would break the pair and writes
  nothing (`v0.1.20 needs herdr-core >= 0.1.11, but the pin holds 0.1.10`).
- **The pin is cross-checked against the downloaded bytes.** The manifest's
  hex hash is converted to SRI, then `nix store prefetch-file` must agree — a
  vendor-hosted manifest has no third-party digest to corroborate it.

## The phone app (Herdr mobile)

Herdr mobile (`dev.herdr.app`) is a separate client of **herdr-core**, not of
this app: it speaks SSH straight to `hc` and never reads `~/.config/herdr-app/`.
Nothing in `settings.json`, `keys.json` or `layouts/` configures it. Its whole
ingress is sshd — no `tailscale serve`, no HTTPS, no account.

The app mints its key on the phone; it lives in `user.nix`'s `sshKey` list with
the same `from=` scope as every other key ([remote-access.md](remote-access.md),
"Who can log in, from where"). It talks only to herdr-core, so agents running in
the herdr TUI never appear on it.

**`hc` starts a core on demand, so no unit is needed.** `hc server status`,
`hc connect` and a first `hc run` from a bare non-interactive SSH session each
bootstrap one through `systemd-run` (transient `hc-serve-*` / `hc-hold-*`
units). A phone arriving after a reboot therefore does not find an empty herd:
it creates the core it needs. That is why nothing in Nix supervises the core —
the core's on-demand start is the design, not an omission.

**Pane environment is split.** `HOME` and `PATH` come from the core's own
environment and stay fixed for its life. `WAYLAND_DISPLAY`, `DISPLAY`,
`DBUS_SESSION_BUS_ADDRESS` and `SSH_AUTH_SOCK` come from the **user manager's
current environment at spawn**, and a display whose socket is missing or refuses
connections is dropped (`hc --skill`, "environment capture"). So a core
bootstrapped over SSH before any graphical login still gives its panes a usable
session later. Measured: a core started with every session variable scrubbed
still spawned panes with `WAYLAND_DISPLAY=wayland-1` and a working
`SSH_AUTH_SOCK`, and a marker set with `systemctl --user set-environment`
appeared in a pane of a core that never had it.

`hc server restart` is the exception and the trap: it re-reads the **caller's**
environment, not the manager's. Restarted from a scrubbed SSH session it keeps
no session variables (measured), which is why the unit in
[herdr.nix](../modules/home/herdr.nix) polls
`systemctl --user show-environment` instead of trusting its own process
environment. Restart a core from the desktop, or expect the display variables to
come back only per spawn.

## Gotchas

- **No service unit starts herdr-core.** The app spawns `herdr-core` on first
  launch and keeps it alive with its own holder, so nothing in Nix supervises
  it. That is deliberate (the core's lifetime is the app's), but it means
  `systemctl --user` shows no herdr-core unit — check it with
  `hc server status` instead. The core also starts on demand from any `hc`
  invocation, which is what the phone app relies on; see "The phone app".
- **`settings.json` typos fail silently.** `Person` is `#[serde(default)]`
  without `deny_unknown_fields` (unlike `ThemeFile`), so a misspelled key is
  ignored rather than reported — the app runs on the default. Only an
  out-of-range `zoom` is an error. Verify a change by its visible effect, not by
  the absence of a complaint.
- **`herdr-app check <mod>` only validates the mod folder.** A broken
  `keys.json` or `settings.json` still prints `check passed`. Validate keys
  against `herdr-app commands` instead.
- **Zero-arg `check` exits 0.** With no path it falls through to the embedded
  `gpui-shell`, prints `expected an application directory`, and returns success.
  Only `check passed: <dir>` on stdout means the mod loaded.
- **`check` needs a live Wayland session**; outside one it panics at compositor
  connect, which is not a mod failure.
- **Read-only mod dirs are fine.** On load the app writes `gpui-kit.d.ts` and
  `jsconfig.json` into a mod folder; for a store link that write fails at
  `debug` level and is explicitly non-fatal. The only cost is no editor
  autocomplete for mod authors.
- **A stray core hijacks every pane's `HOME`.** Core-level `HOME` and `PATH`
  are fixed for the core's life and reach every pane, so a core started with
  `HOME=/tmp/...` gives every pane that home — which looks exactly like "my zsh
  config is gone" (no `.zshrc`, so `zsh-newuser-install` opens). Display and
  keyring variables are resolved per spawn instead, so those still work.
  Check with `hc server status` / `ps -o args= -p <pid>`, not by reading the
  binary's version.
- **The onboarding window is not themed.** Until a core is found the app shows
  its setup screen, which paints the built-in graphite palette
  (`settings::CURRENT` starts as graphite and `settings::set` is only reached
  from the main window). A screenshot of that screen says nothing about the
  theme.
- **Don't launch the app to "look at it"** on a live session: it opens a real
  window over the desktop.

## See also

- [doc/herdr.md](herdr.md) — the herdr TUI (different program, different server)
- [doc/adopting-tools.md](adopting-tools.md) — the ladder this followed
- [modules/home/herdr-app.nix](../modules/home/herdr-app.nix) — the module
- [doc/workflow.md](workflow.md) — rebuild aliases and the release cycle
