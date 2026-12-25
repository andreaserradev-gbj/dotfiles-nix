# Gotchas

- **`git add` before `--flake`.** Flakes see git-tracked files only — the single
  most common footgun; see [doc/workflow.md](workflow.md) and `check-hosts.sh`'s
  untracked-file warning.
- **`/etc/nixos/*` is vestigial once you're on `--flake`.** Every rebuild alias
  here targets this flake — the `nh` ones through `NH_FLAKE`, `nfu` with an
  explicit `--flake` — so this repo is authoritative and the stale files can go;
  see [doc/workflow.md](workflow.md), "Cleaning up `/etc/nixos`".
- **Stale running shell after a switch.** Any rebuild that relocates binaries
  leaves the _current_ shell pointing at old paths — open a new login shell.
- **Neovim bytecode cache goes stale across rebuilds.** `vim.loader` keys its
  luac cache on path + mtime/size, and Nix pins mtime to 1970 with identical
  sizes on same-length edits, so it can serve stale bytecode. A Home Manager
  activation hook clears `~/.cache/nvim/luac` on every switch; the manual
  escape hatch is the same `rm -rf`.
- **`nix flake check` does not check `nixosConfigurations`.** Use
  `./scripts/verify.sh`; it runs the static gates and then host evaluation
  through `./scripts/check-hosts.sh` ([doc/workflow.md](workflow.md)).
- **geekom: the Razer Basilisk V3 intermittently fails USB enumeration after
  reboots or hard power-offs** — when its MCU wedges (`error -71` / `unable to
  enumerate`), AMD's rear root-hub ports on `0000:c8:00.0` lack per-port VBUS
  power switching, so software `xhci_hcd` unbind/rebind cannot power-cycle it,
  and writing `1` to `/sys/bus/pci/devices/0000:c8:00.0/reset` (`pm bus`, no
  FLR, sharing internal bridge `0000:00:08.3` with the USB4/Thunderbolt
  controllers) triggers an `amdgpu` fence timeout and hard reboot on Strix
  Point. The internal front-panel GenesysLogic hub (`05e3:0610` / `05e3:0622`)
  DOES support PPPS: plugging the mouse into one of those ports lets
  `hosts/geekom/usb-mouse-recovery.nix` perform a true VBUS power cycle via
  `uhubctl` (only on unenumerated ports, leaving other devices untouched); rear
  ports require a manual replug. Enabling BIOS ErP / disabling USB power in S5
  also prevents the MCU from staying wedged across power-off. Check:
  `journalctl -u usb-mouse-recovery -b`.
- **geekom: Docker is socket-activated, not started at boot.**
  `features/docker/nixos.nix` sets `virtualisation.docker.enableOnBoot = false`,
  so `docker.service` stays inactive until the first client hits `docker.socket`
  (cold-start takes ~1.1 s; warm calls are instant). Tradeoff: containers with
  `restart: always` do not auto-start on boot until Docker is touched.
- **Thunderbolt peripheral: the display works but its USB features never
  appear = the device was never authorized.** A TBT monitor or dock tunnels
  DisplayPort WITHOUT authentication, so video always comes up; the
  PCIe/USB3 tunnels that carry its internal hub (speakers, camera, dock
  ports) stay down until the device is authorized. Security level is `user`
  on both geekom domains (`boltctl domains`), and
  `iommu_dma_protection = 0` on both, so boltd's free IOMMU auto-enroll path
  is dead there — every new device needs one explicit enrollment. Symptoms:
  `boltctl list` shows the device `connected` with no authorization line
  (`stored: no`, sysfs `authorized: 0`), nothing from it in `lsusb`
  (`nix shell nixpkgs#usbutils -c lsusb` — usbutils is not installed here), and
  GNOME logs `thunderbolt: [name] auto enrollment: no (allowed: no)`.
  Fix, ONCE per device per host: `boltctl enroll --policy auto <uuid>`
  (uuid from `boltctl list`) — stored in `/var/lib/boltd`, survives
  rebuilds and reboots, auto-authorized on every future connect. GNOME Shell
  raises an *Unauthorized Thunderbolt device* notification for one; GNOME
  Settings has no Thunderbolt panel in this build. NOT affected: plain
  DP/HDMI and DP-alt-mode USB-C monitors — no TBT tunneling, so their audio/USB
  failures are a different path (see the Razer entry above for one such
  kernel-side failure).

---

- Daily workflow and rebuild aliases: [doc/workflow.md](workflow.md)
- Reaching a host whose SSH is down: [doc/bare-metal-geekom.md](bare-metal-geekom.md)
