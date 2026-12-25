# Auto-recovery for the Razer Basilisk V3 when USB enumeration fails at boot.
# Cycles VBUS on unenumerated ports of the internal PPPS GenesysLogic hub via
# uhubctl; rear root ports on `0000:c8:00.0` lack PPPS and its `pm bus` PCI
# reset triggers a hard reboot on Strix Point (doc/troubleshooting.md).
{
  pkgs,
  ...
}:

let
  # Vendor:product of the Razer Basilisk V3 and the PPPS GenesysLogic USB2 hub.
  mouseId = "1532:0099";
  pppsHubVendor = "05e3";
  pppsHubProduct = "0610";

  recoveryScript = pkgs.writeShellScript "usb-mouse-recovery" ''
    set -u

    # Wait for slow-but-working enumeration to land before checking; sleeping
    # inside a simple service keeps it off the boot critical chain.
    ${pkgs.coreutils}/bin/sleep 8

    mousePresent() {
      ${pkgs.usbutils}/bin/lsusb -d ${mouseId} >/dev/null 2>&1
    }

    waitForMouse() {
      local i
      for ((i = 0; i < 16; i++)); do
        if mousePresent; then
          return 0
        fi
        ${pkgs.coreutils}/bin/sleep 0.5
      done
      return 1
    }

    if mousePresent; then
      echo "usb-mouse-recovery: mouse ${mouseId} present, nothing to do"
      exit 0
    fi

    echo "usb-mouse-recovery: mouse ${mouseId} absent — starting recovery"

    # Real VBUS power cycle on empty/failed ports of the PPPS hub (uhubctl
    # automatically cycles its paired USB3 hub so VBUS drops).
    for hubDir in /sys/bus/usb/devices/*; do
      [ -r "$hubDir/idVendor" ] && [ -r "$hubDir/idProduct" ] || continue
      if [ "$(<"$hubDir/idVendor")" = "${pppsHubVendor}" ] &&
         [ "$(<"$hubDir/idProduct")" = "${pppsHubProduct}" ]; then
        hubLoc="''${hubDir##*/}"
        deadPorts=""
        for p in 1 2 3 4; do
          if [ ! -d "/sys/bus/usb/devices/''${hubLoc}.''${p}" ]; then
            deadPorts="''${deadPorts:+''${deadPorts},}''${p}"
          fi
        done
        if [ -n "$deadPorts" ]; then
          echo "usb-mouse-recovery: cycling VBUS on PPPS hub ''${hubLoc} ports ''${deadPorts}"
          ${pkgs.uhubctl}/bin/uhubctl -N -l "$hubLoc" -p "$deadPorts" -a cycle -d 2 || true
          if waitForMouse; then
            echo "usb-mouse-recovery: mouse recovered via uhubctl"
            exit 0
          fi
        fi
      fi
    done

    echo "usb-mouse-recovery: mouse still absent — manual replug needed (use a front-panel PPPS port for auto-recovery)"
    exit 1
  '';
in
{
  # Runs once at boot and only when the mouse is absent; nothing watches USB
  # afterwards, so a failure later in the session is still a manual replug.
  systemd.services.usb-mouse-recovery = {
    description = "Recover the USB mouse when it failed to enumerate at boot";
    wantedBy = [ "multi-user.target" ];
    after = [ "systemd-udevd.service" ];
    serviceConfig = {
      Type = "simple";
      ExecStart = "${recoveryScript}";
      # uhubctl needs direct access to USB hub device nodes.
      PrivateDevices = false;
    };
  };
}
