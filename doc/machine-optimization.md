# Machine optimization — `geekom`

Measured, staged optimization record for `geekom` (`kernel 6.18.70`,
`nixos-26.11`), modeled on [doc/local-llm.md](local-llm.md). Every candidate
was benchmarked with ephemeral `nix shell nixpkgs#<pkg>` commands so the host
closure stayed clean, and gated on explicit keep/reject thresholds.

`hplaptop` and `modules/nixos/common.nix` were left completely untouched
(verified with `./scripts/verify.sh --expect-unchanged hplaptop`).

## Summary verdicts (`#1`–`#7`)

| # | candidate | scope / file | verdict | measured result |
| --- | --- | --- | --- | --- |
| `#1` | `vm.dirty_bytes=256M`, `vm.dirty_background_bytes=64M` | `hosts/geekom/default.nix` | **Rejected** | seq 128k p99 `21.38 → 27.52 µs` (max `0.255 → 12.309 ms`); rand 4k bw `3436.24 → 1875.46 MiB/s` (`-45.4%`), p99 `2.256 → 4.448 µs` (max `0.342 → 17.781 ms`) |
| `#2` | TCP BBR + `fq` qdisc | `hosts/geekom/default.nix` | **Kept** | `enp197s0` throughput `208.2 → 241.7 Mbps` (`+16.1%`); persisted across reboot (`bbr` + `fq`) |
| `#3` | Docker socket activation (`enableOnBoot = false`) | `features/docker/nixos.nix` | **Kept** | `docker.service` inactive at boot (`~91.2 MiB` RSS saved, `~1.0 s` off critical chain); cold `docker ps` `1.076 s`, warm `0.015 s` |
| `#4` | `sched_ext` (`scx_lavd` / `scx_bpfland`) | `hosts/geekom/default.nix` | **Rejected** | `hackbench` improved (`0.104 → 0.066 / 0.042 s`), but 1 ms timer-wakeup p99 regressed `50× / 28×` (`80.1 → 4007.9 / 2268.4 µs`); kept stock EEVDF |
| `#5` | `boot.initrd.systemd.enable = true` | `hosts/geekom/default.nix` | **Already active** | `nixos-26.11` removed scripted initrd; `systemd 262.2` already runs in initrd with `rd.systemd.show_status=auto` active |
| `#6` | `nix.optimise.automatic = true` + `500M` journald cap | `hosts/geekom/default.nix` | **Kept** | journal `841.8M → 492.1M` (`-349.7M`), `/` used `546G → 543G` (`~3G` reclaimed); `nix-optimise.timer` active |
| `#7` | Async `Type = "simple"` `usb-mouse-recovery` | `hosts/geekom/usb-mouse-recovery.nix` | **Kept** | removed `8.055 s` from critical chain; `graphical.target` `9.601 s → 8.402 s` (`NetworkManager-wait-online` now dominates) |

## Host facts (stock baseline, 2026-12-22)

- CPU / GPU: AMD Ryzen AI 9 HX 370 (12C/24T), Radeon 890M (`amd-pstate-epp`, `powersave` / `balance_performance`)
- Memory / swap: `54.5 GiB` usable DDR5 (`zram0` `27 GiB`, `0B` used at idle)
- Storage: `nvme0n1p1` vfat `/boot`, `nvme0n1p2` ext4 `/` (`1.9T`, `546G` used pre-`#6`, `543G` post-`#6`)
- Network: active default route `enp197s0` (wired, metric 100); `wlp195s0` (MT7925 Wi-Fi 7, metric 600, `noqueue`); Tailscale active
- Boot baseline (`systemd-analyze`): `8.686s (firmware) + 4.448s (loader) + 442ms (kernel) + 2.865s (initrd) + 9.602s (userspace) = 26.045s` (`graphical.target @9.601s`)
- Critical chain tail (baseline): `docker.service @7.861s +968ms`; top blame `8.055s usb-mouse-recovery.service`, `5.666s NetworkManager-wait-online.service`
- Post-Phase-2 boot (`systemd-analyze`): `5.750s (firmware) + 3.193s (loader) + 529ms (kernel) + 3.011s (initrd) + 8.447s (userspace) = 20.932s` (`graphical.target @8.402s`)
- Post-Phase-2 critical chain tail: `NetworkManager-wait-online.service @2.201s +5.806s` → `network-online.target @8.009s` → `tailscaled.service @8.010s +390ms` → `multi-user.target` / `graphical.target @8.402s`
- Re-check live: `systemd-analyze`, `systemd-analyze critical-chain`, `sysctl net.core.default_qdisc net.ipv4.tcp_congestion_control vm.dirty_ratio vm.dirty_background_ratio vm.dirty_bytes vm.dirty_background_bytes`, `tc qdisc show dev enp197s0`, `systemctl list-timers nix-optimise.timer`, `journalctl --disk-usage`

## Controlled A/B benchmarks

### `#1` VM writeback byte caps (`nixpkgs#fio` 3.42, 3-run median)

Test file: `/tmp/fio-dirty-test.bin` (deleted after each run).

| workload | metric | baseline (`dirty_ratio=20` / `bg=10`) | `dirty_bytes=256M` / `bg=64M` | delta |
| --- | --- | ---: | ---: | ---: |
| seq 128k (`2G`, `--end_fsync=1`) | bw (MiB/s) | `3555.55` | `5704.74` | `+60.4%` |
| seq 128k (`2G`, `--end_fsync=1`) | clat p50 / p99 (µs) | `9.15 / 21.38` | `11.58 / 27.52` | `+26.6% / +28.7%` |
| seq 128k (`2G`, `--end_fsync=1`) | clat max (ms) | `0.255` | `12.309` | `+4727%` |
| rand 4k (`1G`, `--lat_percentiles=1`) | bw (MiB/s) | `3436.24` | `1875.46` | **`-45.4%`** |
| rand 4k (`1G`, `--lat_percentiles=1`) | lat p50 / p99 / p99.9 (µs) | `0.852 / 2.256 / 5.280` | `1.448 / 4.448 / 12.224` | `+70% / +97% / +132%` |
| rand 4k (`1G`, `--lat_percentiles=1`) | lat max (ms) | `0.342` | `17.781` | `+5099%` |

Why rejected: `1G–2G` bursts fit wholly in page cache under `dirty_ratio=20`
(`~10.9 GiB` on `54.5 GiB` RAM), whereas `256M`/`64M` forced active writeback
throttling that spiked max latency `~50×` and cut random 4k throughput nearly in
half. Defaults restored.

### `#2` TCP BBR + `fq` (`enp197s0`, `proof.ovh.net/files/100Mb.dat`, 3-run median)

`speed.cloudflare.com/__down` returned HTTP 403 / 1 byte during testing, so all
three arms measured `https://proof.ovh.net/files/100Mb.dat` (`104,857,600` B)
concurrently with `ping -i 0.2`. Idle baseline RTT (`enp197s0`): gateway p50/p99
`8.02 / 10.90 ms`, WAN (`1.1.1.1`) p50/p99 `23.40 / 27.50 ms`.

| arm | time (s) | throughput (Mbps) | gw p50 / p99 (ms) | wan p50 / p99 (ms) |
| --- | ---: | ---: | ---: | ---: |
| `cubic` + `fq_codel` (baseline) | `4.028` | `208.2` | `35.10 / 118.00` | `73.20 / 139.00` |
| `bbr` + `fq` (**kept**) | **`3.470`** | **`241.7` (`+16.1%`)** | `41.40 / 192.00` | `76.50 / 197.00` |
| `bbr` + `fq_codel` (diagnostic) | `3.997` | `209.9` (`+0.8%`) | `64.20 / 186.00` | `79.40 / 196.00` |

Why kept: `bbr` + `fq_codel` retained the same loaded p99 (`186/196 ms`) while
losing the throughput gain, showing p99 variance is dominated by downstream
router/mesh queue depth during inbound saturation and `fq` pacing is required
for BBR's `+16.1%` throughput gain. `boot.kernelModules = [ "tcp_bbr" ]` ensures
`systemd-sysctl` loads the module before applying sysctls. Tailscale ping and
post-reboot persistence on `enp197s0` passed.

### `#4` `sched_ext` 3-arm A/B (3-run median)

`services.scx` was removed in `nixos-26.11`; arms were trialed via
`services.scx-loader` (`scx-loader 1.1.3`, `scx_rustscheds 1.1.4`) and switched
live with `scxctl` (`nrt` only, never persisted). `schbench` is not packaged in
`nixpkgs` and `cyclictest --policy=other` refused without root/realtime group,
so wakeup latency used `nixpkgs#rt-tests` 2.11 (`hackbench`) plus an
unprivileged 8-thread `1 ms` timer-wakeup jitter harness under 24-thread
`stress-ng`.

| metric | EEVDF (stock) | `scx_lavd` (Auto) | `scx_bpfland` (Auto) |
| --- | ---: | ---: | ---: |
| `hackbench -T -g 2 -f 8 -l 2000` (s) | `0.104` | `0.066` (`-36.5%`) | **`0.042` (`-59.6%`)** |
| 1 ms jitter samples `n` | `75519` | `38604` | `52607` |
| 1 ms jitter p50 / p95 (µs) | `53.8 / 64.8` | `980.3 / 2957.6` | `185.3 / 1600.7` |
| 1 ms jitter **p99** (µs) | **`80.1`** | `4007.9` (**`50×` worse**) | `2268.4` (**`28×` worse**) |
| 1 ms jitter p99.9 / max (µs) | `1048.8 / 7118.9` | `5552.5 / 10954.7` | `4009.1 / 6988.4` |
| `stress-ng matrixprod` 24t (bogo ops/s) | `13455.55` | `13653.26` (`+1.5%`) | `13616.31` (`+1.2%`) |
| PipeWire xruns (before / after) | `0 / 0` | `0 / 0` | `0 / 0` |
| Ollama decode, matched prompt (`100% GPU`) | `28.39 tok/s` | `28.47 tok/s` | `28.53 tok/s` |
| Ollama fresh prefill (`~3.4k` tok) | `529.49 tok/s` | `528.26 tok/s` (`-0.2%`) | `542.17 tok/s` (`+2.4%`) |
| `scx` watchdog kicks / errors | N/A | `0` | `0` |

Note on Ollama decode: Phase 1 baseline measured `30.89 tok/s` with a different
prompt; re-running EEVDF on the exact Phase 4 prompt produced `29.24 → 28.39 →
27.63` (median `28.39 tok/s`), matching `scx_lavd` (`29.48 → 28.47 → 27.77`) and
`scx_bpfland` (`29.50 → 28.53 → 27.89`). `sched_ext` had zero decode penalty;
`#4` was rejected purely on the `28×–50×` periodic timer-wakeup p99 regression
under full CPU saturation.

### `#3`, `#5`, `#6`, `#7` operational checks

- **`#3` Docker socket activation**: post-reboot `systemctl is-active docker.socket` → `active`, `docker.service` → `inactive`; first cold `time docker ps` → `1.076 s` (`docker.service` → `active`), warm → `0.015 s`.
- **`#5` Stage-1 systemd initrd**: setting `boot.initrd.systemd.enable = true` fails evaluation on `nixos-26.11` (`Scripted initrd has been removed`). `journalctl -b` confirms `systemd 262.2` `Running in initrd.` with `rd.systemd.show_status=auto` active on the kernel command line.
- **`#6` Disk & journal**: `nix-optimise.timer` active (daily schedule); journal auto-trimmed `841.8M → 492.1M` (`~500.1M` steady-state), `/` used `546G → 543G` after one-shot `sudo nix store optimise`.
- **`#7` Async `usb-mouse-recovery`**: `systemd-udevd` active `20:29:20`, `usb-mouse-recovery` started `20:29:22`, logged `mouse 1532:0099 present, nothing to do` at `20:29:30` (8 s settle off the critical chain). Razer Basilisk V3 present at `/sys/bus/usb/devices/3-5`. Pre-existing harmless warning noted in journal: `ProtectProc=no` is ignored by systemd (`default` is the valid value).

## Paste-ready ephemeral benchmark commands

```sh
# #1 writeback check (delete file afterwards)
nix shell nixpkgs#fio -c fio --name=seq --filename=/tmp/fio-dirty-test.bin --direct=0 --bs=128k --rw=write --size=2G --end_fsync=1 && rm -f /tmp/fio-dirty-test.bin

# #2 active-route throughput + loaded latency
curl -o /dev/null -s -w "%{time_total}s %{speed_download}B/s\n" https://proof.ovh.net/files/100Mb.dat &
ping -i 0.2 -c 30 1.1.1.1; wait

# #4 IPC + batch CPU throughput
nix shell nixpkgs#stress-ng nixpkgs#rt-tests -c bash -c 'stress-ng --cpu 24 --timeout 15s >/dev/null 2>&1 & sleep 1; hackbench -T -g 2 -f 8 -l 2000; wait'
nix shell nixpkgs#stress-ng -c stress-ng --cpu 24 --cpu-method matrixprod --metrics-brief --timeout 20s
```

## Explicitly out of scope

- `#8`–`#11`: zram VM sysctls (`0B` swap used at idle), `/tmp` tmpfs (competes with the ~26 GiB Ollama pool and Rust builds), dropping `oh-my-zsh`, and `noatime` / `nmi_watchdog=0` (noise-floor ROI).
- `NetworkManager-wait-online.service` (`5.806 s`): uncovered once `#7` left the critical chain; separate future evaluation only.
- `hplaptop`: deferred until on-site access; unchanged vs `verified`.
