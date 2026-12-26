# TB710FU Clean-Room Status

> Authoritative compact status (hard limit: <= 80 lines; enforced by `.githooks/pre-commit`).
> `main` holds the hardware-verified `pl298` baseline; `dev` is ahead with `pl319`–`pl355` and clean-room governance updates.

## Hardware-Verified Subsystems (`pl298` Baseline, 2026-12-22)

- **Adreno 750 NativeMetal & 60/120/144 Hz Display (`pl298`, PR #26 + #32 + `0044` lock-free)**:
  - Zero-copy 4-pipe DPU direct scanout (`VIG0..3`, `copy=0`) with flash-free 60/120/144 Hz HFP-DFPS, early pre-vblank fence recheck (`fwait`), and HS DCS switching.
  - NativeMetal V2 (`UniXNU/NativeMetal@24d1597`, patches `0001`–`0053`): A750 GMEM DS-clear fusion, flat TLS per-draw SDS dedup, small-buffer view pool, IOSurface prefault, lock-free non-purgeable `contents`, `BlitCopyBuffer` byte-range hazard tracking, 32 B+ `CP_MEMCPY` coalescing, bounded FC LRU (`0049`), UBO specialization (`0050`), RO/host-mapped blits (`0051`–`0052`), and BC7 copy bounds (`0053`, 7/7 hardware verified).
  - PlayCover MCPE 16-chunk (`3200×2000`): static **72 → 114.3 FPS**, active 15s movement **80.1 FPS**, 0 GPU faults; Java 26.4.1 (`3200×2000`) **56.9 FPS**.
- **Power Modes, Dynamic MPIDR CPUFreq & Boot Reliability (PR #20 + #22 + #24 + #30 + #34)**:
  - Dynamic `/cpus/*/reg` MPIDR-to-EPSS domain mapping + power-mode-aware CPU/GPU thermal envelopes (`Saver`/`Balanced`/`Performance`, 93.5°C emergency floor) synced with `pmset powermode`.
  - Independent USB input & signed battery net power reporting, optional `--ram-gib 12` UEFI profile, empty SCfg v2 ADT header, parked extra VM idle compressor, and LUN4 `boot_b` `0x7F` boot-retry preservation.
- **Lenovo 3-Pin Pogo Keyboard & Touchpad (PR #12, `8e94964`)**: PM8550B `ldob1`/`ldob8` rails, QUP1_SE7 921600 8N1 half-duplex GENI UART, 3-state `owb_ppp` parser, `IOLock`-serialized HID keyboard + multi-finger touchpad.
- **USB 3.0 5 Gbps OTG Host (`Tb710fuOtg`)**: SM8650 QMP USB3 PHY + DWC3 + `AppleUSBXHCI` bridge (`kern.tb710fu_otg_usb3=8`); 5 Gbps in 254 ms, 89–90 MB/s auto-mount, clean return to `COM5` CDC.
- **Iris33 HW Video Decode/Encode (`Tb710fuIris`)**: SM8650 Iris33 (`vpu33_4v.mbn`) + native `AppleAVD` H.264/HEVC/HEIC decode & `VtParavirt` (`phase=2 stage=6 err=0 fault=0`).
- **Sensors, Auto-Brightness, Camera & Controls**: `Tb710fuSensors` (`tb710fu-als=1`, `sensors.pack`) drives STK6B9X CoreBrightness + gravity/accel; `OPDTouchControl` owns menu bar/widgets/auto-rotate; `Tb710fuCamera` auto-enables at `+18s`.
- **Audio (`Tb710fuAudio`)**: Four AW88461 speakers (`0x34`–`0x37`) with persistent volume/mute + WCD9395 dual mics over ADSP AudioReach 48 kHz stereo DMA + CoreAudio HAL.
- **Wi-Fi 7 & Bluetooth (WCN7850, PR #14 + #16 + #38)**: `wifi=5` native `IO80211Controller` + `unixnu-wpa_supplicant` (CN 5 GHz + ch157, SAE/OWE/802.11r, cold-boot `airportd` auto-join `sta=6`, 0% loss); `bt=4` 3 Mbaud UART + QCA IBS + VSC shim.
- **Platform Standby & Core Platform**: Internal UFS APFS root + persistent Data + `/` capacity forwarding (`0024`), NT36532 SPI touch, dual SY7758 backlight, ADSP GLINK battery/`AppleSMC`, `platform-sleep=1` single-press Power/Hall wake, App Store/FairPlay, PlayCover.

## In-Tree `dev` Additions (`pl319`–`pl355`, Updated 2026-12-27)

> Stage note: `pl326`–`pl355` hardware-verified on macOS 27.3 (latest `pl355`: `C733A198-2116-3869-AE4D-5B2C6B4ACE9F`); `pl355` live physical sleep/wake `DCS 0x28/0x29` press-cycle and earlier `pl319`–`pl325l` items remain pending final sign-off.

- **SoC Scheduling, Idle Power & Deep Standby (`pl344c`–`pl355`, Hardware-Verified)**:
  - Linux-EAS-style all-P-busy `P→E` overflow gating (`0046`), 2 ms prime rebalance IPI rate-limit (`0039`), 2-tick `SustainedLoad` L3 (2035 MHz) / DDR lvl 9 unlock, and default A720 turbo OPP + EPSS `hw_mhz` telemetry: `CPU_1T = 186.02`, `CPU_6T = 1006.41 Miter/s`, `5T = 2.894 GHz`, `MEM_LAT 2M / 64M = 4.99 / 124.06 ns`.
  - Adaptive PSCI `CPU_SUSPEND` idle (`armcpu-psci-idle=2`, `pd=24..29, err=0`) gated by `sheng_sched_has_active_gpu_render()`, `perfctlCsw` idle 35% knee gate (`d2(X4)` idle `2564 → 1766 MHz`, net bright-screen idle `-1.5 W`), `231 MHz` Performance idle GPU floor, 120 Hz touch drag cap + 4 Hz dark-panel touch backoff, 10 Hz sleep wake poll, Dual-DSI `DCS 0x28/0x29` + VBlank mask during sleep, and `org.unixnu.audiomxd-guard` stopping pre-login `audiomxd`+`configd` 119% CPU spin.
  - Boot reliability: kernel-native `ShengUfs` LUN4 `boot_b` `0x7F` auto-mark (`0019` + `org.unixnu.boot-successful`) and removal of `serial=3 debug=0x14e`.

- **Memory Reclamation, 12 GiB Compat & Hang/Sleep Fixes (`pl339`–`pl343b`, Hardware-Verified)**:
  - Low-bank `outside` RAM adoption (`0044`): filtered `0x880000000` 64 KiB alignment sliver and fixed 16K `ROUND_L1` VA underflow (`ARM_TT_TWIG_OFFMASK`), jumping usable RAM **`5.885 → 7.142 GiB`** (`+1,287 MiB`; `unixnu-tb710uefi@d4a545c` holds the matching 48-row 8G / 12G builds).
  - Wired-aware VM pressure & 16K compactor (`0040`–`0043`): 16K compactor frag threshold `3/8` (`1.81M → 2.6k`), default shared-region AUTH nesting (`vm.user_pte_pages` `155 → 44 MiB`), `<=8 GiB` adaptive wire/vnode/kdebug caps (preserving full 12 GiB limits), GPU pressure watermark, and UBWC4 16-entry companion slot persistence (`GopDisplaySupport.cpp`).
  - Hard-hang & sleep-death fixes: `0028` PSCI idle timer-migration (`migrated <= 0` guard preventing orphaned timers on screen-off), `Tb710fuBacklightPm.cpp` QUP1 `WRAP1_COMMON` unvote race fix, and `Tb710fuA750Driver.cpp` `gGpuResetting` DCVS/reset guard.

- **Performance & Memory Optimizations (`pl326`–`pl338`, Hardware-Verified)**:
  - Cache & ARM crypto `sysctl` exposure (`0038`: L1 64 KiB, L2 256/512 KiB, `FEAT_AES/PMULL/SHA1/SHA256=1`; Python SHA256 `1.51 → 2.05 GB/s`).
  - Cortex-X4 (`cpu5`) prime pset affinity, steal-guard & idle compaction (`0039`: `1T UI/IN/DF` on `cpu5` `0% → 24.0% / 25.2% / 19.0%`).
  - UFS 4.0 16 KiB PRDT + 4-slot direct read pipeline (`0018`: `F_NOCACHE` seq read `898 → 1390–1519 MB/s`, 4K QD1 `16,026 IOPS`).
  - Per-CPU sharded `perfctlCsw` counters (`Tb710fuCpuFreq.cpp`), opt-in `tb710fu-cpufreq-turbo` (kept default `0` after `pl336` 4T/6T regression), native `kc-segment-release=1` (`+40.14 MiB` physical RAM reclaimed, `0` bytes dropped), and persistent `-j2` tablet build script (`scripts/build-tb710fu-local.sh`).
- **DPU UBWC 4.0 Direct Scanout (`pl322`–`pl325g`)**: `gUbwcMode=2` default in `GopDisplaySupport.cpp`, gated on GPU first-write fence + copy-on-promote (`0055`) + companion cache clean; pending final MCPE/cold-boot sign-off.
- **Hybrid 16K CPU / 4K GPU Pages & Swap (`pl325`–`pl325l`)**: 16K CPU + 4K GPU SMMU hybrid pages (`Adreno740@0bd6c5e`), swap activation fix + A750 CS tex coherency & UBWC4 reuse flag init (`pl325l`).
- **SoC Scheduling, Memory & Thermal (`R1`–`R3`, `pl319`–`pl321`, `pl325k`)**: 4-cluster Edge topology, CLPC-lite `sched_perfcontrol`, LLCC CPUSS SCID 1, BWMON-LLCC/DDR memlat, GPU ACD, smooth CPU thermal taper, GPU OPP cap at 903 MHz (`pl325k` hardware bin ceiling), and lock-window FUS wake deferral (`56ff922`).
- **Clean-Room Governance (2026-12-25)**: Split XNU patches into L1 `patches/xnu/core/` (`13/15`) + L1.5 `patches/xnu/platform/` (`31`); `manifests/bootargs.toml` bidirectional validator passing.

## Open Items

- **UBWC 4.0 & Hybrid 16K/4K Sign-Off**: Validate `gUbwcMode=2` cold-boot stability, 0 GPU faults, and `vm_stat`/swap behavior on hardware.
- **GPU OPP 950/1000 MHz Root Cause**: Isolate ACD vs BCL (`gpu opp/acd0/bcl0`) on `exp/` branch to replace the `pl325k` 903 MHz cap.
- **L0 Clean Baseline & Probe Hygiene**: Rebuild `manifests/baseline.lock.json` from a non-checkpoint signed build; migrate `pl325h/i/j` diagnostic controls off `dev` or gate as telemetry.
- **Minor Polish**: cold-login dynamic wallpaper delay; BlueTool ~5 s vendor query on BT power toggle.

## Branch Baseline

- **`main`**: Synced with hardware-verified `pl298` (PRs #12–#38).
- **`dev`**: Ahead of `main` with `pl319`–`pl325l`, UEFI extraction (`unixnu-tb710uefi`), and L1/L1.5 governance updates.
