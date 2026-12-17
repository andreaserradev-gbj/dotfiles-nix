# mddog + its Catppuccin Mocha theme. Dev-gated like lazygit: geekom uses it
# from herdr-app's float-mdd (mods/float-mdd), hplaptop never sees it.
{
  lib,
  osConfig,
  pkgs,
  ...
}:
let
  # Prebuilt — modules/home/mddog-prebuilt.nix says why. The version of record
  # is modules/home/tool-pins.json, which `nfb` bumps.
  mddog = pkgs.callPackage ./mddog-prebuilt.nix { };
in
lib.mkIf osConfig.local.dev.enable {
  home.packages = [ mddog ];

  # Read-only store links: the theme is a relative path from the config
  # directory (mddog resolves it there). The theme is written for the
  # Catppuccin Mocha terminals this setup uses (foot, herdr-app).
  xdg.configFile."mddog/config.toml".source = ../../config/mddog/config.toml;
  xdg.configFile."mddog/catppuccin-mocha.css".source = ../../config/mddog/catppuccin-mocha.css;
}
