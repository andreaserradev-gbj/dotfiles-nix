# The niri session's NixOS half. Not a seam (no `local.*` option): a host
# imports this feature BY NAME and sets `local.desktop.session = "niri"` itself,
# because the choice is the host's.
{
  pkgs,
  ...
}:
{
  # The channel's niri still ships a niri-session whose blanket
  # `systemctl --user import-environment` makes systemd 260 print a deprecation
  # warning on the login VT; the fixed script in config/niri/niri-session is
  # installed OVER it, as a script swap rather than a source patch so the Rust
  # build stays cache-substitutable.
  #
  # The guard fails the build once the packaged script loses the blanket call;
  # that is the signal to delete this override and config/niri/niri-session.
  programs.niri.enable = true;
  programs.niri.package =
    (pkgs.symlinkJoin {
      name = "niri-session-fixed";
      paths = [ pkgs.niri ];
      postBuild = ''
        if ! grep -q "systemctl --user import-environment" $out/bin/niri-session; then
          echo "!! the packaged niri-session no longer has the blanket import:" >&2
          echo "!! upstream shipped the fix — delete this override and" >&2
          echo "!! config/niri/niri-session." >&2
          exit 1
        fi
        rm -f $out/bin/niri-session
        cp ${../../config/niri/niri-session} $out/bin/niri-session
        chmod +x $out/bin/niri-session
        patchShebangs $out/bin/niri-session
      '';
    }).overrideAttrs
      (_: {
        # displayManager.sessionPackages asserts `providedSessions`, which
        # symlinkJoin does not inherit from the package it joins.
        passthru.providedSessions = pkgs.niri.providedSessions;
      });
  # Fullscreen capture for the screen-toolkit plugin: the module wraps
  # gsr-kms-server with cap_sys_admin+ep, so it is promptless — the
  # portal-gnome chooser does not render under niri (xdg-desktop-portal#2039).
  programs.gpu-screen-recorder.enable = true;

  # Each is a GNOME `mkDefault` the greetd cutover would otherwise drop: ibus
  # off kills its autostart entry, dconf serves HM `dconf.settings`,
  # gnome-keyring backs the lock screen's PAM unlock.
  i18n.inputMethod.enable = false;
  programs.dconf.enable = true;
  services.gnome.gnome-keyring.enable = true;

  # The shell is installed and given its sound theme by the module; `niri`'s
  # `spawn-at-startup "noctalia"` in config/niri/config.kdl stays the only
  # launcher, so the systemd user service stays off and nothing double-starts.
  programs.noctalia.enable = true;

  # The merged `environment.systemPackages` order is load-bearing
  # (doc/dendritic-pattern.md), so this list keeps the importing host's order.
  # xwayland-satellite must be ON PATH because the nixpkgs module passes
  # enableXWayland = false; hplaptop gets nautilus/gvfs/loupe from GNOME, so
  # those are the session's own.
  environment.systemPackages = [
    # Supreeeme/xwayland-satellite#540: round toplevels per wp_fractional_scale_v1;
    # doc/niri-session.md tracks removal once nixpkgs ships the fix.
    (pkgs.xwayland-satellite.overrideAttrs (old: {
      patches = (old.patches or [ ]) ++ [ ./xwayland-satellite-round-half-up.patch ];
    }))

    # Double-click viewers the MIME defaults in features/niri/mime.nix target.
    pkgs.nautilus
    pkgs.gvfs
    pkgs.loupe
    pkgs.celluloid

    # Region picker for screen-toolkit's region recording and its
    # Annotate Window click waiter.
    pkgs.slurp

    # PATH tools for the community capture plugin (config/noctalia/config.toml);
    # a missing one degrades a single feature. pulseaudio is here only for
    # pactl, notify-send for the recording toast.
    pkgs.hyprpicker
    pkgs.tesseract
    pkgs.zbar
    pkgs.bc
    pkgs.wl-screenrec
    pkgs.wf-recorder
    pkgs.ffmpeg
    pkgs.mpv
    pkgs.pulseaudio
    pkgs.satty
    pkgs.libnotify

    # Wayland capture and input synthesis for computer-use-linux MCP.
    pkgs.grim
    pkgs.ydotool
    pkgs.wtype
  ];

  # Active-seat /dev/uinput access for computer-use-linux and user ydotoold.
  hardware.uinput.enable = true;
  services.udev.extraRules = ''
    KERNEL=="uinput", SUBSYSTEM=="misc", TAG+="uaccess", OPTIONS+="static_node=uinput"
  '';

  # trash://, mtp://, sftp:// … reach GIO clients only through gvfs's modules,
  # which GNOME exported and this session must too (dconf's own dir merges in).
  # imagemagick stays in features/desktop/nixos.nix: a session host has that
  # seam on, so repeating it would name one store path twice.
  environment.sessionVariables.GIO_EXTRA_MODULES = [ "${pkgs.gvfs}/lib/gio/modules" ];
}
