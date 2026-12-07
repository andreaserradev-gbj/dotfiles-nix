{
  lib,
  osConfig,
  pkgs,
  unstablePkgs,
  ...
}:
# agy — Google Antigravity (CLI + IDE), adopted per doc/adopting-tools.md.
#
# Gate is dev AND desktop, the same pair herdr-app.nix uses: geekom is the only
# host with both (the VM has no compositor, hplaptop has no dev tooling). The CLI
# rides the same gate as the IDE on purpose — one host, one sign-in, and the VM
# never gets a subscription-bound binary it exists to test around.
#
# Both packages are unfree, come from the unstable pin, and are installed
# UNMODIFIED: Google's terms permit the harness through its supported
# interfaces and prohibit modifying or bypassing it (doc/agy.md, "Policy").
# Never patch, wrap or script agy.
let
  # `unstablePkgs` is legacyPackages — a set with no `config`, so the stable
  # tree's allowUnfreePredicate (modules/nixos/common.nix) does not reach these
  # packages. A second instance from the SAME pin keeps the allow-list local and
  # leaves every other unstable consumer byte-identical.
  #
  # `localSystem`, not `system`: same drvPath, no deprecated argument form. This
  # is a package SET, not a nixosSystem.
  denied = [
    "antigravity-cli"
    "antigravity-ide"
  ];
  agyPkgs = import unstablePkgs.path {
    localSystem = {
      system = pkgs.stdenv.hostPlatform.system;
    };
    config.allowUnfreePredicate = p: builtins.elem (lib.getName p) denied;
  };
in
lib.mkIf (osConfig.local.dev.enable && osConfig.local.desktop.enable) {
  home.packages = [
    agyPkgs.antigravity-cli
    agyPkgs.antigravity-ide
  ];
}
