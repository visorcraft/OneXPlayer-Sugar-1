<p align="center">
  <img src="assets/sugar1_lineage_banner.png" alt="OneXPlayer Sugar 1 - LineageOS 24 (Android 17)" width="760">
</p>

<p align="center">
  <b>Breathe new life into your OneXPlayer Sugar 1 with LineageOS 24 (Android 17).</b>
  <br />
  OneXPlayer moved on from the Sugar 1, leaving great dual-screen hardware stuck on an aging Android 14 build.
  This project makes it easy to upgrade to Android 17 for modern features, fresh security fixes, faster performance, and a purpose-built dual-screen experience, with safety checks built in every step of the way.
</p>

<p align="center">
  <img src="https://img.shields.io/badge/OS-LineageOS%2024%20(Android%2017)-167C80?logo=lineageos&logoColor=white" alt="LineageOS 24 (Android 17)" />
  <img src="https://img.shields.io/badge/SoC-Snapdragon%20G3%20Gen%203%20(SG8350P)-E11D48" alt="Snapdragon G3 Gen 3" />
  <img src="https://img.shields.io/badge/release-lineage24--20261211--r8-0EA5E9" alt="Release lineage24-20261211-r8" />
  <img src="https://img.shields.io/badge/verified-minisign%200224D7EC27BFF6A5-10B981" alt="Minisign verified" />
  <img src="https://img.shields.io/badge/license-GPL--3.0--only-blue" alt="License: GPL-3.0-only" />
</p>

> [!WARNING]
> **Proceed at your own risk - this process will wipe your device.**
>
> Unlocking your bootloader, flashing firmware, and rooting your device all carry inherent risks, including data loss or potentially bricking your hardware. While the steps and guarded scripts here worked cleanly on our own Sugar 1, there are no guarantees. If you are not comfortable with the possibility of bricking your device, do not proceed. By following this guide, you do so entirely at your own risk; the authors and contributors assume no responsibility or liability for your device or any outcome of your actions.
>
> **Back up all game saves, photos, and personal files before you begin.**

---

## Screenshots

| Ghost Galleon Hero (6.01" Top) | Ghost Galleon Grid (Starter Pins) | Sugar 1 Toolbox Dashboard |
|:---:|:---:|:---:|
| ![Ghost Galleon Hero](assets/screenshots/ghost_galleon_hero.jpg) | ![Ghost Galleon Grid](assets/screenshots/ghost_galleon_grid.jpg) | ![Sugar 1 Toolbox Dashboard](assets/screenshots/toolbox_dashboard.jpg) |

| Calibrated Performance Profiles | Dual-Display &amp; Fusion | 20 Hardware RGB Effects |
|:---:|:---:|:---:|
| ![Performance Profiles](assets/screenshots/toolbox_performance.jpg) | ![Display and Fusion](assets/screenshots/toolbox_display_fusion.jpg) | ![RGB Firmware Effects](assets/screenshots/toolbox_rgb_effects.jpg) |

| Stacked Dual-Screen Home (`6.01"` Top Hero + `3.92"` Bottom Grid) |
|:---:|
| <img src="assets/screenshots/dual_screen_home.jpg" alt="OneXPlayer Sugar 1 Dual-Screen Home running Ghost Galleon v0.17.4" width="560" /> |

---

## Quick start

Follow the full step-by-step walkthrough in **[`INSTALL.md`](INSTALL.md)**. The entire conversion runs through a single guided, guarded script (`scripts/sugar1-install.sh`) that verifies every input against [`release/release.lock`](release/release.lock) before touching the device:

```sh
# 1. Check host tools and current Sugar 1 state (read-only)
scripts/sugar1-install.sh --doctor

# 2. Verify stock OTA, auto-download & verify LineageOS 24 GSI, build flash & restore sets
scripts/sugar1-install.sh --prepare --ota /path/to/otapackage.zip

# 3. Check unlock eligibility and print your unit-specific manual unlock command (read-only)
scripts/sugar1-install.sh --unlock-check

# 4. Run full preflight checks, confirm wipe, and flash LineageOS 24 to slot _b
scripts/sugar1-install.sh --flash

# 5. Root init_boot_b with Magisk (auto-downloads verified APK & detects patched image)
scripts/sugar1-install.sh --magisk

# 6. Fetch signed r8 assets (minisign 0224D7EC27BFF6A5) and install the full Sugar 1 stack
scripts/sugar1-install.sh --tweaks
```

> [!NOTE]
> `scripts/sugar1-install.sh --tweaks` downloads the signed [`lineage24-20261211-r8`](https://github.com/visorcraft/OneXPlayer-Sugar-1/releases/tag/lineage24-20261211-r8) release, verifies every SHA-256 and APK signing certificate against [`release/release.lock`](release/release.lock), and installs Thermal Guard, display fixes, device identity, Adreno drivers, Sugar 1 Toolbox, Ghost Galleon, and systemless Widevine L3 DRM. Pass `--no-launcher` to keep stock Quickstep, `--no-gpu` to skip the Adreno driver pair, or `--no-widevine` to skip Widevine L3.

---

## What you get

### System, identity &amp; Google Play

- **📱 LineageOS 24 (Android 17, SDK 37)** - Clean, modern AOSP/Lineage base running on both internal OLED panels (`2160×1080` top + `1240×1080` lower) with Google Play Store &amp; Play Services support (via the included MindTheGapps/GMS guidance in [`INSTALL.md`](INSTALL.md)).
- **🎬 Widevine L3 DRM (SD Streaming)** - Installed automatically via the reversible `sugar-widevine-l3` Magisk module (`scripts/install-widevine-l3.sh`), enabling Widevine L3 software DRM so you can watch DRM-protected **SD content** in streaming apps (hardware Widevine L1 is not possible on the Sugar 1 because OneXPlayer never licensed Qualcomm Widevine/CPZ or provisioned a factory L1 keybox in TrustZone).
- **🏷️ Permanent `ONEXSUGAR SUGAR 1` Identity** - Systemless Magisk module (`sugar-device-identity`) sets all 12 stock system-side `ro.product.*` properties so Android, games, and benchmarks report `ONEXSUGAR SUGAR 1` permanently across reboots.
- **🧭 Dual-Panel Ergonomics** - Prebuilt static overlays (`sugar-display-overlays.zip`, zero host SDK required) put the 3-button navigation bar at the bottom in landscape, enable landscape launcher rotation, keep the soft keyboard usable with the built-in gamepad attached, and synchronize lower-panel rotation (`scripts/sync-lower-panel-rotation.sh`) when playing upside-down.

### Dual-screen launcher &amp; hardware control

- **🎮 [Ghost Galleon `v0.17.4`](https://github.com/visorcraft/GhostGalleon) (Default Home)** - Open-source (GPL-3.0) gamepad-first dual-screen launcher bundled and set as the default `HOME` launcher automatically. Owns both primary `HOME` (top) and `SECONDARY_HOME` (bottom) cleanly, auto-configures the **One X Sugar** profile (`onex-sugar`) + battery/clock status pill on first run, seeds starter pins (**Sugar 1 Toolbox**, **Google Play Store**, **Settings**, **Browser**, **Magisk**), supports live screen swap (`X`), seamless cross-screen D-pad Up/Down focus transfer between top and lower panels, and cleanly reclaims displays on **End session**.
- **🛠️ [OneXPlayer Sugar 1 Toolbox `v26.12.9`](https://github.com/visorcraft/OneXPlayer-Sugar-1-Toolbox)** - Clean-room native replacement for stock Sugar Console, pinned by digest and signing certificate:
  - **Dual-Display Fusion** - Renders one seamless `3400×1080` canvas across both landscape panels via a root `SurfaceControl` host with full touch forwarding and zero SystemUI replacement.
  - **Calibrated Quiet / Balanced / Performance Profiles** - 25 tuned Qualcomm `pineapple` WALT, `uclamp`, `core_ctl`, DDR/LLCC `bwmon`, and Adreno nodes with a 5-second drift guard across all three modes.
  - **Zero-RPM Fan Curves &amp; Power** - Silent `0 RPM` below `50 °C` (Auto) or `58 °C` (Quiet), Quick `99%`, manual duty slider, supervised bypass charging, and custom charge limits.
  - **All 20 Hardware RGB Effects (`0x01`–`0x14`)** - 12 animated effects (including 6 hidden stock firmware animations), 7 blink presets, solid color picker, and 4 brightness steps.
  - **Gamepad, Key Mapping, Overlay &amp; Recording** - Virtual gamepad with ABXY/shoulder swap, stick deadzone, mouse mode, button/touch remapping, floating in-game overlay, and top-panel screen recording.

### Cooling &amp; graphics

- **🛡️ Thermal Guard `v1.4` (Installed First, Always)** - Independent root Magisk daemon that resolves the `pwmfan` hwmon node dynamically and protects the `SG8350P` even if the Toolbox crashes or is removed: forces `99%` fan at `80 °C`, clamps CPU clocks at `103 °C` (3 samples), and powers off at `110 °C` (3 samples). `scripts/install-tweaks.sh` refuses to install anything else until Thermal Guard is proven running.
- **⚡ Upgraded Adreno Driver Pair** - OpenGL ES `V@0762.49` (Xiaomi 14 `houji`) paired with Qualcomm Vulkan `v886.6` (`d19dedb9cd`) as clean systemless Magisk modules.

---

## Benchmarks &amp; efficiency

Measured on the OneXPlayer Sugar 1 (`SG8350P`, 3.30 GHz Cortex-X4 + Adreno 750) running **Geekbench 6.7.1 for Android AArch64** after cold reboot with zero manual commands (full methodology and thermal logs in [`HARDWARE.md`](HARDWARE.md)):

| Configuration | Single-Core | Multi-Core | GPU OpenCL | GPU Vulkan | Report |
|---|---:|---:|---:|---:|---|
| Stock Sugar 1 (Android 14, reference) | 2,240 | 7,000 | - | - | Reference |
| RedMagic 9S Pro (3.40 GHz 8 Gen 3 Leading) | 2,310 | 7,225 | - | - | [CPU 18203280](https://browser.geekbench.com/v6/cpu/18203280) |
| **Sugar 1 on LineageOS 24 (Performance)** | **2,314** | **7,272** | **17,307** | **22,621** | [CPU 19582928](https://browser.geekbench.com/v6/cpu/19582928) · [OpenCL](https://browser.geekbench.com/v6/compute/7012247) · [Vulkan](https://browser.geekbench.com/v6/compute/7012248) |

**Idle efficiency:** In **Quiet** mode with a single screen (smaller panel off), `0%` brightness, and the fan turned off, idle power draw sits at **`1.40 W`** - an estimated **~15.7 hours** of screen-on idle runtime on the 5,700 mAh (~22 Wh) battery.

Battery power draw measured under sustained 4-thread CPU load across Toolbox `v26.12.7+` profiles:

| Mode | CPU Ceilings (`p0 / p2 / p5 / p7`) | GPU Cap | Total Draw | Peak Core | Zero-RPM Fan Threshold |
|---|---|---|---:|---:|---|
| **Quiet** (`power_save=1`, X4 paused) | `1.34 / 1.61 / 1.50 / 1.59 GHz` | `366 MHz` | **4.39 W** | **49.0 °C** | `0 RPM` below **58 °C** |
| **Balanced** (~85% efficiency knee) | `1.80 / 2.44 / 2.25 / 2.63 GHz` | `680 MHz` | **8.78 W** | **67.2 °C** | `0 RPM` below **50 °C** |
| **Performance** (full unlocked) | `2.27 / 3.15 / 2.96 / 3.30 GHz` | `1050 MHz` | **10.74 W** | **94.6 °C** | `0 RPM` below **50 °C** |

---

## Hardware &amp; installer safeguards

| Property | Pinned / Verified Value |
|---|---|
| **Device** | OneXPlayer Sugar 1 (`ONEXSUGAR SUGAR 1`, product `pineapple`) |
| **SoC / GPU / RAM / Storage** | Snapdragon G3 Gen 3 (`SG8350P`) · Adreno 750 · 16 GB RAM · 512 GB UFS 4.0 |
| **Displays** | Port 131 `6.01"` `2160×1080` OLED + Port 132 `3.92"` `1240×1080` OLED |
| **Required Stock Base** | International `V1.0.10.8.CN.G` (`eng.builde.20251212.105623`) |
| **Active Slot** | **Slot `_b` ONLY** - slot `_a` has no `system_a` and is unbootable |
| **Release Signature** | Ed25519 minisign key ID **`0224D7EC27BFF6A5`** ([`release/minisign.pub`](release/minisign.pub)) |

Every installer script is fail-closed and backed by automated stub test suites (`scripts/test-*.sh`):

- **Strict partition allowlist (`_b` suffix only):** Never flashes `abl`, `xbl`, `tz`, `hyp`, `uefi`, `aop`, `modem`, `boot`, `dtbo`, `vendor`, `odm`, `product`, `system_ext`, or `recovery`. Only `init_boot_b` is patched for Magisk, from your own unit's stock image.
- **Never switches to slot A, never relocks, never retries failed writes:** Every refused preflight aborts before writing a single byte.
- **Zero-trust staging:** Root payloads are staged inside root-owned `0700` directories and digest-checked before installation; nothing is copied as root from `/data/local/tmp`.
- **Full stock restore kit:** `scripts/prepare-images.sh` extracts and verifies the stock restore images so `scripts/flash-lineage.sh --restore-stock` can always return to stock Android 14.

---

## Documentation

| Document | Contents |
|---|---|
| **[`INSTALL.md`](INSTALL.md)** | Complete guided installation walkthrough (Linux/macOS + Windows notes, Google Play Store, verification) |
| **[`UNLOCK.md`](UNLOCK.md)** | Bootloader unlock record, `ufsno`+`sxyd` mechanism, menu behavior, rejected commands, and stock restore notes |
| **[`LINEAGE.md`](LINEAGE.md)** | Partition allowlist/denylist, failure modes, slot B rules, and stock restore commands |
| **[`HARDWARE.md`](HARDWARE.md)** | Full hardware audit, sysfs/HID verification commands, Geekbench 6.7.1 results, and power calibration |
| **[`SETUP.md`](SETUP.md)** | Exact chronological record of the 2026-12-09 backup, unlock, flash, fixes, and thermal guard history |
| **[`SugarConsole.md`](SugarConsole.md)** | Analysis of what stock Sugar Console can and cannot do on Android 17 |
| **[`release/README.md`](release/README.md)** | Pinned asset manifest, SHA-256 table, minisign verification, and release-cutting procedure |

### Related repositories

- **[`visorcraft/OneXPlayer-Sugar-1-Toolbox`](https://github.com/visorcraft/OneXPlayer-Sugar-1-Toolbox)** - Native replacement for Sugar Console (Kotlin/Compose app + C11 Magisk root daemon + Dual-Display Fusion host).
- **[`visorcraft/GhostGalleon`](https://github.com/visorcraft/GhostGalleon)** - Open-source (GPL-3.0) dual-screen handheld Home launcher bundled by default.

---

## Non-redistribution &amp; license

This repository does **not** redistribute OneXPlayer's stock OTA, extracted stock partition images, the LineageOS GSI image, Google's Widevine APEX binary, or third-party APKs pulled from stock firmware. Obtain the stock OTA directly from OneXPlayer as documented in [`INSTALL.md`](INSTALL.md); the installer downloads the pinned LineageOS GSI, Magisk APK, and upstream Widevine APEX directly from their upstream sources and verifies every SHA-256 digest before use.

Scripts, tooling, and documentation in this repository are licensed under the **GNU General Public License v3.0** ([`GPL-3.0-only`](https://spdx.org/licenses/GPL-3.0-only.html)) - see [`LICENSE`](LICENSE). The bundled **[Ghost Galleon](https://github.com/visorcraft/GhostGalleon)** APK attached to releases is likewise licensed under **GPL-3.0** with full source published upstream.

This is an independent community project and is not affiliated with or endorsed by OneXPlayer, One-Netbook, Qualcomm, or the LineageOS Project.
