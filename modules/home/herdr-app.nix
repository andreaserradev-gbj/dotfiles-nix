{
  config,
  lib,
  osConfig,
  pkgs,
  user,
  ...
}:
# herdr-app — the desktop client for herdr-core, a *different* program from the
# herdr TUI in herdr.nix (same vendor, separate server, no shared agents).
#
# Gate is dev AND desktop: only a host with a real compositor can run a GUI
# app, and only a dev host wants it. geekom is the only host with both; hplaptop
# has desktop but no dev.
#
# This module owns only YOUR files. The app writes docs, shipped layouts/mods,
# state and sockets into ~/.config/herdr-app itself, so the three mod folders
# and the theme are linked per file and never as a whole directory.
let
  herdrApp = pkgs.callPackage ./herdr-app-prebuilt.nix { };
  herdrCore = pkgs.callPackage ./herdr-core-prebuilt.nix { };
  herdrNvim = pkgs.callPackage ./herdr-nvim-prebuilt.nix { };
in
lib.mkIf (osConfig.local.dev.enable && osConfig.local.desktop.enable) {
  home.packages = [
    herdrApp
    herdrCore
    herdrNvim
  ];

  # Store links: read-only is correct here. keys.json matches none of the
  # shipped versions, so the app's "untouched defaults" rewrite never fires.
  xdg.configFile."herdr-app/keys.json".source = ../../config/herdr-app/keys.json;
  xdg.configFile."herdr-app/themes/catppuccin-mocha.json".source =
    ../../config/herdr-app/themes/catppuccin-mocha.json;
  xdg.configFile."herdr-app/mods/float-lazygit".source = ../../config/herdr-app/mods/float-lazygit;
  xdg.configFile."herdr-app/mods/float-nvim".source = ../../config/herdr-app/mods/float-nvim;
  xdg.configFile."herdr-app/mods/float-devdash".source = ../../config/herdr-app/mods/float-devdash;
  xdg.configFile."herdr-app/mods/float-mdd".source = ../../config/herdr-app/mods/float-mdd;

  # settings.json is the one file the app WRITES (zoom, and anything the
  # settings screen changes). It resolves symlinks before a write
  # (persist::write_atomic -> resolve_target), so a store link would either fail
  # or be replaced: out of store, the write lands in the repo and shows up in
  # `git diff`, which is the Mac's behaviour too.
  #
  # Out of store, so the write lands in the checkout the user edits — the same
  # directory `nrb`/`nh` assume, derived the same way from the flake identity in
  # user.nix rather than spelled out twice.
  home.file.".config/herdr-app/settings.json".source =
    config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/${builtins.baseNameOf user.repo}/config/herdr-app/settings.json";

  # StartupWMClass is the app's Wayland app_id (main.rs sets it to "herdr-app"
  # unless HERDR_APP_ID overrides it); without a match a launcher shows a
  # second, unnamed icon next to the running window.
  #
  # The icon path comes from the package's share/icons tree. Do NOT install it
  # beside the binary: `update::find_root` treats a directory holding both
  # herdr-app and herdr-app.svg as a release folder, and keeping them apart is
  # what makes the self-updater inert under Nix (doc/herdr-app.md, "The
  # self-updater is inert by layout").
  xdg.desktopEntries.herdr-app = {
    name = "Herdr";
    comment = "Terminals and coding agents on herdr-core";
    exec = "${herdrApp}/bin/herdr-app";
    icon = "herdr-app";
    categories = [ "Development" ];
    settings."StartupWMClass" = "herdr-app";
  };
}
