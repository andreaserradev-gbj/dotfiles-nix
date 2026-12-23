# Auto-recovery for the Razer Basilisk V3 when USB enumeration fails at boot.
# Cycles VBUS on any unenumerated port of the internal PPPS GenesysLogic hub
# first (a true software replug), then falls back to PCI reset + xHCI rebind
# of `c8:00.0` for rear root ports (doc/troubleshooting.md).
{
  pkgs,
  ...
}:

let
  # Vendor:product of the Razer Basilisk V3, the PPPS GenesysLogic USB2 hub,
  # and the xHCI PCI function carrying both (bus numbers can shift across boots).
  mouseId = "1532:0099";
  pppsHubVendor = "05e3";
  pppsHubProduct = "0610";
  xhciPci = "0000:c8:00.0";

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

    # Stage 1: real VBUS power cycle on empty/failed ports of the PPPS hub
    # (uhubctl automatically cycles its paired USB3 hub so VBUS drops).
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

    # Stage 2: unbind, hardware PCI reset, and rebind of the xHCI controller.
    echo "usb-mouse-recovery: bouncing xHCI controller ${xhciPci}"
    if echo "${xhciPci}" > /sys/bus/pci/drivers/xhci_hcd/unbind 2>/dev/null; then
      if [ -w "/sys/bus/pci/devices/${xhciPci}/reset" ]; then
        echo 1 > "/sys/bus/pci/devices/${xhciPci}/reset" 2>/dev/null || true
      fi
      ${pkgs.coreutils}/bin/sleep 2
      echo "${xhciPci}" > /sys/bus/pci/drivers/xhci_hcd/bind || true
    else
      echo "usb-mouse-recovery: unbind failed — falling back to module reload"
      ${pkgs.kmod}/bin/modprobe -r xhci_hcd 2>/dev/null || true
      ${pkgs.coreutils}/bin/sleep 1
      ${pkgs.kmod}/bin/modprobe xhci_hcd || true
    fi

    if waitForMouse; then
      echo "usb-mouse-recovery: mouse recovered"
    else
      echo "usb-mouse-recovery: mouse still absent after bounce — manual replug needed"
      exit 1
    fi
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
      # Sysfs bind/unbind, PCI reset, and uhubctl require direct root device access.
      PrivateDevices = false;
    };
  };
}
