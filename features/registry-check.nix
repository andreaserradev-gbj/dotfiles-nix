# registry-check.nix — the dead-code guard `deadnix` cannot provide.
#
# `deadnix --fail` (a CI gate) flags unused `let` bindings and unused lambda
# patterns. It does NOT flag an unused attrset entry. A name-keyed registry
# therefore has a dead-code hazard deadnix cannot see: a feature that is
# registered but named by nobody. This check closes that gap.
#
# Run it as:
#
#   nix eval --json --impure --expr 'import ./features/registry-check.nix'
#
# On success it prints { "ok": true, "orphaned": [], ... } and exits 0; on
# failure it throws, naming the orphaned features, and exits non-zero — so it is
# usable as a CI step as-is.
#
# The scanner, the matching rule and the shape check live in
# features/registry-check-lib.nix; its own behaviour is pinned by
# features/registry-check-test.nix. This file only says WHICH registry and WHICH
# files to check.
let
  lib = import ./registry-check-lib.nix;

  # The files that can name a feature: the flake (the shared import list), the
  # Home Manager entrypoint, and every .nix file under every host directory — a
  # host may import a feature from any file it pulls in, not just its
  # default.nix, and a host directory may gain a subdirectory later.
  consumerFiles = [
    ../flake.nix
    ../home.nix
  ]
  ++ builtins.concatMap lib.nixFilesIn (
    map (name: ../hosts + "/${name}") (builtins.attrNames (builtins.readDir ../hosts))
  );
in
lib.checkRegistry {
  registry = import ./registry.nix;
  files = consumerFiles;
}
