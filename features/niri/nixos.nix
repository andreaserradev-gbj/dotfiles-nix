# The niri session's NixOS half: the compositor, its packages and the services
# GNOME used to provide. Not a seam — there is no `local.*` option here. A host
# that wants the session imports this feature BY NAME from the registry and
# sets `local.desktop.session = "niri"` itself: the setting stays with the host
# because it is the host's choice, not the feature's.
{
  pkgs,
  ...
}:
{
  # The channel's niri 26.04 still ships a niri-session that calls the
  # blanket `systemctl --user import-environment`; systemd 260 answers that
  # with "Calling import-environment without a list of variable names is
  # deprecated", and niri-session runs with its stdout on the login VT, so
  # the warning prints on screen during login. Upstream fixed it (niri
  # 4adbf00) but no release carries it yet, so the fixed script is carried
  # in config/niri/niri-session and installed OVER the packaged one.
  #
  # Installed after the build, not patched into the source: niri is a
  # buildRustPackage, so patching its tree would invalidate the cargo build
  # and rebuild niri from source on every CI run (~15 min). Replacing one
  # installed script leaves the Rust build untouched and cache-substitutable
  # (the join builds in seconds).
  #
  # The guard fails the build once the packaged script no longer has the
  # blanket call — that is the signal that upstream shipped the fix, and this
  # override and config/niri/niri-session should both be deleted.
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
        # The nixpkgs module puts this package in displayManager.sessionPackages,
        # which asserts the package carries `providedSessions`; symlinkJoin does
        # not inherit the passthru of the package it joins.
        passthru.providedSessions = pkgs.niri.providedSessions;
      });
  # Recording backend for the fullscreen paths of the screen-toolkit plugin
  # (config/noctalia/config.toml): the module wraps gsr-kms-server with
  # cap_sys_admin+ep, so capture is promptless — the
  # xdg-desktop-portal-gnome chooser this avoids does not render under niri
  # (xdg-desktop-portal#2039). Region recording uses wl-screenrec instead.
  programs.gpu-screen-recorder.enable = true;

  # Explicit-enable trio for the niri session, each currently a GNOME
  # `mkDefault` the greetd cutover would otherwise silently remove with GNOME:
  # ibus off kills the keyboard-notification autostart entry (its NotShowIn
  # fires under niri), dconf serves HM `dconf.settings`, gnome-keyring backs
  # the lock screen's PAM unlock. Same pattern as bluetooth in
  # features/desktop/nixos.nix.
  i18n.inputMethod.enable = false;
  programs.dconf.enable = true;
  services.gnome.gnome-keyring.enable = true;

  # The packages that make that session usable. The merged
  # `environment.systemPackages` order is load-bearing
  # (doc/dendritic-pattern.md), so the list keeps the importing host's
  # original order:
  #   noctalia           — the shell. `pkgs.noctalia` is overlayed to
  #                        `unstablePkgs.noctalia` by the importing host
  #                        (hosts/geekom/default.nix); the overlay rather than a
  #                        swap here because the Home Manager validator below
  #                        runs the same `pkgs` (features/niri/home.nix).
  #   xwayland-satellite — niri's X11 integration needs this ON PATH; the
  #                        nixpkgs module passes enableXWayland = false, so
  #                        without it every X11 app is unavailable and niri
  #                        logs "error spawning xwayland-satellite".
  #   nautilus/gvfs/loupe/celluloid — Files plus the Trash/mount backend no file
  #                        manager has built in, and the double-click viewers the
  #                        MIME defaults in features/niri/mime.nix target
  #                        (org.gnome.Loupe.desktop,
  #                        io.github.celluloid_player.Celluloid.desktop).
  environment.systemPackages = [
    # The niri session's shell and its X11 bridge, for the reasons given
    # above.
    pkgs.noctalia
    # The greeter's package: it is started as the `greeter` user, which needs
    # both the binary and the polkit action under /share/polkit-1 (the pkexec
    # appearance sync).
    pkgs.noctalia-greeter
    pkgs.xwayland-satellite

    # Files and viewers. hplaptop gets nautilus/gvfs/loupe from GNOME itself, so
    # these are the niri session's own; celluloid has no GNOME owner.
    pkgs.nautilus
    pkgs.gvfs
    pkgs.loupe
    pkgs.celluloid

    # Region picker for screen-toolkit's region recording and its
    # Annotate Window click waiter.
    pkgs.slurp

    # PATH tools for the community capture plugin alexander/screen-toolkit
    # (config/noctalia/config.toml); a missing tool degrades single features.
    # satty serves markup while the shell's own annotate IPC (5.3.0+) is not
    # what the installed plugin release asks for, notify-send the recording
    # toast (the plugin's own notify API is text-only).
    # translate-shell (optional upstream) and hyprctl (Hyprland-only) are
    # omitted; pulseaudio is here only for pactl.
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
  ];

  # GIO clients learn trash://, mtp://, sftp:// … through gvfs's GIO modules;
  # GNOME exported them via GIO_EXTRA_MODULES, so this session must too — dconf
  # starts the variable with its own dir and the lists merge. Next login.
  #
  # imagemagick is NOT repeated here: features/desktop/nixos.nix installs it
  # for PDF work on every desktop host, and a session host always has that seam
  # on, so both lists would name the same store path.
  environment.sessionVariables.GIO_EXTRA_MODULES = [ "${pkgs.gvfs}/lib/gio/modules" ];
}
