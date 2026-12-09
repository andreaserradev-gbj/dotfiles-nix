# AGENTS.md — orientation for AI agents working in this repo

One flake, two hosts (`geekom`, `hplaptop`, both x86_64-linux), two layers
(system + Home Manager) built by one `nixos-rebuild`.
Start from the [README](README.md) for the model and the
[documentation index](README.md#documentation-index) for task-specific depth.

## Golden rules — violating any of these breaks the build or the machine

1. **`git add` before any `--flake` command.** Flakes only see git-tracked
   files; an untracked new module is invisible to evaluation, and the error Nix
   prints for it is `Path 'X' … is not tracked by Git` with the `git add` that
   fixes it.
2. **Never touch `system.stateVersion` / `home.stateVersion`.** They are one-way
   migration-semantics flags pinned at install time, not release indicators.
   Upgrading the NixOS release never changes them
   (see [doc/workflow.md](doc/workflow.md), "Upgrading to a new NixOS release").
3. **Blast radius: `modules/` moves every host; `hosts/<host>/` moves one.**
   `./scripts/check-hosts.sh` prints each host's `drvPath` and marks every host
   `unchanged` / `MOVED` against `origin/verified`; pass
   `--expect-unchanged <host>` to make a guarded move fail the run. A move is
   fine when you can explain it: `nvd diff` between the two closures — or
   `nix store diff-closures` on a host without `nvd`, which includes
   `hplaptop` — where an empty package diff is a real explanation. A move you
   cannot name is the failure. `hplaptop` is updated by her user running
   `nrb`, so she must not move unless you meant her.
4. **`nix flake check` does not evaluate `nixosConfigurations`.** The gate is
   `./scripts/verify.sh` (static checks, then host evaluation via
   `check-hosts.sh`), and its untracked-file warning comes first for a reason:
   a green result on a stale tree is worse than a red one. The same script is
   what CI's `evaluate` job and the `nfc` alias run.
5. **The import graph's SHAPE is load-bearing for `drvPath`.** The module
   system computes the final module list with `builtins.genericClosure`
   (breadth-first, `lib/modules.nix:570`) and `lib.types.listOf`
   (`lib/types.nix:743-790`) concatenates list-valued contributions in that
   order — so `environment.systemPackages` (six contributors here) is ordered
   by traversal, and that order propagates `system.path` → `dbus-1` → `etc` →
   the toplevel. Reordering the imports, or adding a level to the graph (a
   wrapper module, a merged file), moves `drvPath`s with **zero content
   change**. A path-valued entry adds no level and is safe; a module-valued
   one is not. A move is acceptable only when it is named —
   [doc/dendritic-pattern.md](doc/dendritic-pattern.md) has the measurements.

## Working rules

- **Comments explain why, briefly.** Read the surrounding comments before changing
  code, and don't delete one you haven't understood. When writing one: say why the
  code is the way it is *now*, in as few lines as it takes. No history ("used to",
  "was removed", dates, "verified on …"), no versions, line numbers or counts —
  point at the source (`tool-pins.json`, `git log`). A rationale lives in one place;
  elsewhere, point to it. When the reasoning changes, rewrite the comment, don't
  append to it. History belongs in the commit message.
- **Assets are verbatim.** `config/<tool>/…` is copied, not templated — edit the
  file itself, not a generator (there is none).
- **Formatting** is `nixfmt` via `nix fmt`; the pre-commit hook `.envrc` installs
  only *checks* it (`nixfmt --check`) and rejects the commit — running the
  formatter is yours to do.
- **Language** for all docs and comments: English.
- **Library/API docs via context7.** When a task needs library, tool, or API
  documentation, use the `context7` MCP tools (resolve the library, then query
  its docs) instead of relying on training data — the config lives in
  `modules/home/omp.nix`.
- **A feature registry holds PATHS, read as plain data.** No `lib.evalModules`,
  no `deferredModule`, no `apply` shim, no `flake-parts`, no `import-tree`: a
  path is not a module, so it adds no level to the import graph and the
  traversal — and every `drvPath` derived from it — is unchanged. A
  module-valued entry adds a level and moves `drvPath`s.
- **A list-valued registry entry is spliced FLAT with `++`**, at the position
  it replaces — never nested inside the import list, which fails evaluation
  with "Module imports can't be nested lists" rather than moving anything
  quietly.
- **A feature name is not an option.** The registry says where a feature
  lives; the import lists say which features a host gets. A seam module stays
  in `commonModules` even when only one host enables it, because it *defines*
  `local.<name>` — a host that cannot see the option cannot set it to `false`.

## Release cycle — branch → PR → CI → squash merge → cleanup → verify on main

1. **Branch** from `main`, short descriptive name (`fix/lazygit-clipboard`
   style). A trial can run entirely uncommitted: working tree + `git add` is
   enough for flake eval (golden rule 1), and `git restore --staged
   --worktree` plus one rebuild is the whole revert. Branch and commit only
   once the change is accepted.
2. **PR** → CI: `evaluate` (the same `./scripts/verify.sh` gate used locally)
   plus a build matrix for exactly the hosts whose `drvPath` moved vs
   `verified`; `gate` is the single required check. Branch protection itself
   lives in the GitHub UI — see the two assumptions at the top of
   `.github/workflows/ci.yml`, which nothing in the repo can assert.
3. **Auto squash merge**: squash and auto-merge are enabled repo-wide
   (squash commit message style `PR_TITLE`). Enable auto-merge on the PR;
   GitHub squashes it the moment the gate goes green. One commit per PR
   keeps `main` bisectable.
4. **Branch cleanup is automatic**: `delete_branch_on_merge` is on, so the
   remote PR branch dies with the merge. Delete the local one by hand
   (`git branch -d <name>`). The `verified` ref is never touched — only PR
   head branches are deleted on merge.
5. **Verify on `main`**: the squash push re-runs CI, and `advance-verified`
   fast-forwards `verified` — the ref hplaptop's `nrb --refresh` pulls
   ([doc/workflow.md](doc/workflow.md), `modules/home/maintenance.nix`), so
   Elisa installs only commits CI has already built green. geekom is rebuilt
   by hand from `main`. While `main` is red, `verified` stops advancing and
   the laptop silently stops receiving updates.

## Task routing

The [README's documentation index](README.md#documentation-index) maps each
topic to the doc that owns it — rebuilds and release upgrades
([doc/workflow.md](doc/workflow.md)), installs (the two bare-metal docs),
dev shells ([doc/dev-environments.md](doc/dev-environments.md)), adopting a tool
([doc/adopting-tools.md](doc/adopting-tools.md)), the niri session
([doc/niri-session.md](doc/niri-session.md)), feature layout and the import-order
property ([doc/dendritic-pattern.md](doc/dendritic-pattern.md)), and gotchas
([doc/troubleshooting.md](doc/troubleshooting.md)).

## Verification before claiming success

1. `git add` the changed files.
2. Diff adds more comment lines than code lines? Cut before committing.
3. `./scripts/verify.sh` — static checks plus host evaluation; every host must
   still evaluate, and the `drvPath` deltas must match your intent (shared
   change → both hosts move; host change → exactly one moves). It compares dynamically against
   `origin/verified`, so a named move needs nothing recorded; use
   `--expect-unchanged <host>` for the hosts that must not move.
4. Docs changed? Check every `](...)` link resolves and keep files under
   ~500 lines (split when a doc grows past that).
5. **Push issued?** A commit whose CI fails cannot reach hplaptop, but fix or
   revert it promptly — see "Release cycle" above, step 5.
