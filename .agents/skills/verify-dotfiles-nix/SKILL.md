---
name: verify-dotfiles-nix
description: >
  Verify changes in the dotfiles-nix NixOS flake: evaluate every host, run the
  CI lint gates, diff host closures, and build changed toplevels — all without
  activating anything on the running machine.
---

# Verify dotfiles-nix

The "app" is the flake itself: two NixOS hosts (`geekom`, `hplaptop`) built from
one `nixosConfigurations` set. There are no servers, ports, services, or seed
data. Verification = **evaluate → lint → diff → build**. Activation
(`nrs` / `nrt` / `nrb` / any `nh os switch`) is NEVER agent-run: it mutates the
machine and needs the user's explicit go-ahead (see "Activation" below).

## Rules that gate everything

1. **`git add` changed files before any flake command.** Nix evaluates the git
   INDEX, not the working tree; an untracked file is invisible to it. The error
   (`Path 'X' … is not tracked by Git`) only appears after you started — check
   `git status --porcelain` first.
2. **`nix flake check` is not a gate here.** It does not evaluate
   `nixosConfigurations`, so a typo in the host you are not sitting on passes it.
3. **Never touch `system.stateVersion` / `home.stateVersion`** — pinned at
   install time, one-way migration-semantics flags.
4. The agent typically runs ON a build target (e.g. geekom). Eval and build are
   safe there; activation is not.

## 1. Evaluate — the multi-host gate

```bash
./scripts/check-hosts.sh
```

Exit 0 + one `<host> <drvPath> [state]` line per host (~20 s warm), where
`state` is `unchanged vs verified` / `MOVED vs verified`:

```
geekom   /nix/store/…-nixos-system-geekom-26.05….drv  [MOVED vs verified]
hplaptop /nix/store/…-nixos-system-hplaptop-26.05….drv  [unchanged vs verified]
```

- It prints an `!! WARNING: untracked files` block BEFORE any result when the
  tree is dirty in the git-index sense — never reason from a green run that
  showed this warning; `git add` and rerun.
- A host you did not mean to touch must keep the SAME drvPath; the drvPath is
  the identity CI compares against the `verified` ref.
- The comparison is dynamic: every host is marked against `origin/verified` in
  one evaluation pass, and a move is reported, not failed — CI hands exactly the
  movers to the build matrix. The hard stop is `--expect-unchanged <host>`
  (repeatable): that host must come back `unchanged`, and a guard that cannot be
  proven (no `verified` ref, no baseline drvPath for the host, an eval failure)
  fails too. Nothing is recorded in the repo, so an input bump needs no extra
  step.

## 2. Static gates — what CI's `evaluate` job runs

```bash
./scripts/verify.sh             # every static gate, then host evaluation
```

That single entrypoint is what CI's `evaluate` job and the `nfc` alias both run,
so local and CI cannot drift. It runs, in order:

```bash
nix fmt -- --ci                 # treefmt + nixfmt, check mode: "0 changed" = pass
nix develop -c bash -euo pipefail -c '
  statix check .                # antipattern lint
  deadnix --fail                # dead code (the --fail is what makes it a gate)
  shellcheck -x …               # the scripts CI lints
  bash scripts/test-scripts.sh  # PATH-stubbed check-hosts/nfb tests
  python3 -B -m unittest config/agy/test_statusline.py
'
nix eval --json --impure --expr 'import ./features/registry-check.nix'
nix eval --json --impure --expr 'import ./features/registry-check-test.nix'
nix eval --json --impure .#nixosConfigurations --apply 'import ./features/sops-check.nix'
nix eval --json --impure --expr 'import ./features/sops-check-test.nix'
```

The two `*-test.nix` evals are negative controls: they fail when a checker stops
catching what it exists to catch, so a green run means the gates were proven to
bite. First run fetches the formatter (~seconds from cache). `error (ignored):
SQLite database … is busy` lines from the eval cache under concurrent nix calls
are ignorable noise.

## 3. Diff — which hosts moved, and what moved inside them

`check-hosts.sh` already prints one line per host; its matrix mode answers "what
must be built" from the SAME evaluation pass:

```bash
./scripts/check-hosts.sh                                # all hosts vs `verified`
./scripts/check-hosts.sh --baseline <ref>               # compare against another ref
./scripts/check-hosts.sh --changed-json                 # JSON array on stdout only
./scripts/check-hosts.sh --matrix-hosts geekom,hplaptop \
  --matrix-file /tmp/matrix.json                        # CI's build candidates
```

The JSON array (empty `[]` = nothing moved, nothing to build) goes to stdout with
`--changed-json`; every human line goes to stderr, so the two never mix. Unknown
host names fail loudly. The baseline is evaluated at the REF's own commit and
lock, not the local checkout — a lock bump legitimately moves every host.

To explain a moved host at package level, diff the two drvPaths:

```bash
# baseline sha comes from check-hosts.sh's stderr line: "baseline: <ref> @ <sha>"
old=$(nix eval --raw "github:<owner>/<repo>/<baseline-sha>#nixosConfigurations.<host>.config.system.build.toplevel.drvPath")
new=$(nix eval --raw ".#nixosConfigurations.<host>.config.system.build.toplevel.drvPath")
nix store diff-closures "$old" "$new"    # or: nvd diff "$old" "$new" where nvd exists
```

An empty package diff is a valid explanation (drvPath moved for a non-package
reason); a nonempty diff must be nameable package by package. `hplaptop` has no
`nvd` — use `nix store diff-closures` there.

## 4. Build — the real proof, still non-mutating

```bash
nix build ".#nixosConfigurations.<host>.config.system.build.toplevel" --print-build-logs
```

- Substitutes from `cache.nixos.org`; only hosts whose drvPath MOVED need this.
  An identical drvPath is the same derivation already built green on `verified`
  — rebuilding it proves nothing (CI skips it for the same reason).
- Creates a `result` symlink in cwd — gitignored; remove or leave.

## 5. Activation — never autonomous

| Command | Effect | Agent may run? |
| --- | --- | --- |
| `nrp` (`nh os build`) | build + diff, no activation | yes |
| `nrs` (`nh os switch --ask`) | activate + set boot default | only with explicit user go-ahead |
| `nrt` / `nrb` | activate now / stage for next boot | only with explicit user go-ahead |

Procedure and hazards live in `doc/workflow.md` ("Which rebuild command, and
from where"): run `nrs` over SSH or via the loopback seam, never from a
graphical console on a host without the seam; kernel moved → reboot regardless;
a green switch is not proof the machine boots. Report `nrp`'s diff to the user
and stop — activation is their call.

## Evidence checklist ("verified" means all of these)

1. `check-hosts.sh` green with no untracked warning; unchanged hosts kept their
   drvPath, exactly the intended hosts moved (guard them with
   `--expect-unchanged`).
2. `./scripts/verify.sh` green (it runs the whole static gate list).
3. Its matrix/MOVED output matches intent (which hosts moved, vs `verified`).
4. Every MOVED host's toplevel built from cache substitution.
5. Closure diff explained: every package delta named, or empty and explained.

## Cleanup

No processes to stop. `result*` symlinks are gitignored. Store paths stay until
the user runs GC (`ngca`). Trial edits revert with
`git restore --staged --worktree` plus one rebuild — nothing else persists.
