# The only path in: greetd + noctalia-greeter on VT1. Lives with this host like
# usb-mouse-recovery.nix — hplaptop keeps GDM and must not see greetd. The
# session option that dropped GDM lives in features/desktop/nixos.nix.
#
# The greeter comes from `services.displayManager.noctalia-greeter`, which owns
# greetd, accounts-daemon, the polkit action and the greeter.toml symlink into
# /var/lib/noctalia-greeter; this file supplies the settings and the boot-time
# wallpaper staging the module has no opinion about. sync.toml (appearance
# sync state from the session) is runtime-written, never Nix-owned.
#
# The wallpaper must live in the greeter's own directory: per upstream docs the
# [appearance.wallpaper] path is read by the `greeter` account, which cannot see
# the user's 0700 home.
# regreet was removed with the theme trial (static-image polish was tried
# first and rejected on the real panel).
{
  lib,
  pkgs,
  user,
  ...
}:

{
  # Boot and handoff polish for the graphical path: without a splash, the
  # kernel/systemd console text sits in the tty1 buffer and shows through for
  # ~1 s between the greeter exiting and niri's first frame (greetd owns
  # vt 1, nothing repaints until the session shell uploads the wallpaper).
  # `quiet` stops systemd's status lines and loglevel 3 keeps kernel
  # err-level lines (amdgpu display-init REG_WAIT spam) out of that buffer,
  # so the handoff shows a plain black beat instead of unreadable text; both
  # streams remain in the journal. greetd's unit already orders itself
  # After=plymouth-quit-wait.service, so the splash ends exactly when the
  # greeter takes the display.
  boot.plymouth.enable = true;
  # Mocha to match the session's scheme (foot.nix et al.); one flavor per
  # build (variant arg, default macchiato), installed as catppuccin-<variant>.
  boot.plymouth.theme = "catppuccin-mocha";
  boot.plymouth.themePackages = [ (pkgs.catppuccin-plymouth.override { variant = "mocha"; }) ];
  # Wiki HiDPI section: without DeviceScale the two-step spinner renders at
  # its native ~1080p size on the 4K panel — a seconds-long speck that reads
  # as nothing. DeviceTimeout beyond the stock 8s covers boots where the DP
  # link trains after amdgpu binds (debug log: heads failed until the panel
  # settled, then an idle quit).
  boot.plymouth.extraConfig = ''
    [Daemon]
    DeviceScale=2
    DeviceTimeout=60
  '';
  boot.kernelParams = [
    "quiet"
    "rd.udev.log_level=3"
    "rd.systemd.show_status=auto"
  ];
  boot.consoleLogLevel = 3;

  # The first plymouth-era reboot froze at the final kernel restart — the
  # journal shows userspace shutdown completing cleanly — and needed a
  # physical power-off; every pre-plymouth reboot the same day was clean.
  # The shutdown-side splashes are the only shutdown-path delta, so they are
  # unplugged first: the boot splash stays, plymouthd simply never starts
  # for reboot/halt/poweroff. If the freeze survives this, plymouth is
  # exonerated and the reboot path itself needs looking at.
  systemd.services.plymouth-reboot.wantedBy = lib.mkForce [ ];
  systemd.services.plymouth-halt.wantedBy = lib.mkForce [ ];
  systemd.services.plymouth-poweroff.wantedBy = lib.mkForce [ ];

  # Password auth only: a daily workstation with sops secrets and SSH keys on
  # disk. `passwordlessSyncUsers` keeps its empty default, so the appearance
  # sync authenticates as an admin instead of the logged-in user.
  #
  # Boot-time wallpaper staging, split across two settings names because the
  # type keys inside ONE path sort alphabetically — `C` would run before `r`
  # and copy the file it was about to delete. The names also order against the
  # module's own `10-noctalia-greeter` directory rule, which must create
  # /var/lib/noctalia-greeter first. Re-staged on every boot rather than once:
  # the source is the user's file and this is the only form the `greeter`
  # account, which cannot read a 0700 home, can serve.
  systemd.tmpfiles.settings."11-noctalia-greeter-wallpaper-remove" = {
    "/var/lib/noctalia-greeter/wallpaper-declarative.jpg".r = { };
  };
  systemd.tmpfiles.settings."12-noctalia-greeter-wallpaper" = {
    "/var/lib/noctalia-greeter/wallpaper-declarative.jpg".C = {
      mode = "0644";
      user = "greeter";
      group = "greeter";
      argument = "${user.homeDirectory}/Pictures/Wallpapers/3d-render-bloom-3840x2160-27150.jpg";
    };
  };

  # The greeter's own keymap: the session reads its layout from
  # systemd-localed (features/desktop/nixos.nix, from `user.keyboardLayout`),
  # but this compositor parses its own greeter.toml, so the value must match or
  # the password keys differ between the greeter and the session. numlock
  # matches config/niri/config.kdl. The wallpaper path is the staged copy
  # above, never the user's home.
  services.displayManager.noctalia-greeter = {
    enable = true;
    settings = {
      keyboard = {
        layout = user.keyboardLayout or "us";
        numlock = true;
      };
      appearance = {
        # A builtin scheme on purpose: the wallpaper must survive it, which is
        # why this greeter needs a build that applies [appearance.wallpaper]
        # outside a fully-populated Synced scheme.
        scheme = "Catppuccin";
        theme_mode = "dark";
        wallpaper = {
          path = "/var/lib/noctalia-greeter/wallpaper-declarative.jpg";
          fill_mode = "crop";
        };
      };
      output = {
        # Same panel and scale as the user session, so the handoff does not
        # rescale the display. The name is the greeter's stable identifier
        # (`noctalia-greeter outputs --details`).
        name = "PNP(BNQ) - BenQ PD3220U - HDMI-A-1";
        scale = 1.25;
      };
    };
  };
}
