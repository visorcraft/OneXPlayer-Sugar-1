# Install LineageOS 24 on the OneXPlayer Sugar 1

This guide installs the pinned `lineage24-20261211-r8` release: LineageOS 24 (Android 17), Thermal Guard `v1.4`, permanent `ONEXSUGAR SUGAR 1` device identity, prebuilt display overlays, the Adreno OpenGL/Vulkan driver pair, OneXPlayer Sugar 1 Toolbox `v26.12.9` (including host-rendered dual-display Fusion), **[Ghost Galleon](https://github.com/visorcraft/GhostGalleon) `v0.17.4`** as the default dual-screen Home launcher (with One X Sugar device profile, battery/clock status pill, and starter Home pins including Sugar 1 Toolbox and Google Play Store), and systemless **Widevine L3 DRM** (for SD streaming playback).

Run the commands from this repository's root directory. The guided installer uses `~/sugar1-lineage` as its work directory, with prepared flash images in `images/` and stock restore images in `stock/`.

## Before you start

- This release is tested and pinned only for the **international** stock build **`V1.0.10.8.CN.G`** on slot **B**. Slot A is unbootable and has no `system_a`. Never run `fastboot set_active a`, and never relock the bootloader while LineageOS or the disabled vbmeta images are installed.
- Do not substitute the Chinese `1.0.10.4.CN` OTA, another GSI, or a generic `pineapple` phone ROM.
- Unlocking the bootloader erases userdata. The LineageOS flash deliberately erases it again. Back up `/sdcard`, app data, and anything else you need before starting.
- Keep `~/sugar1-lineage/stock/` permanently. Its verified stock images are your restore kit; the flash script refuses to proceed without them.
- Charge the device above 30%, leave it connected to USB, and disconnect other Android devices.
- The manual flash reproduced by `flash-lineage.sh --apply` booted on one Sugar 1. The guarded script also passes 23 stub-device assertions covering refusals, the exact write allowlist, and the first-boot keyboard fix. It has not been exercised with `--apply` on a broad set of hardware. The guarded scripts check the pinned build, slot, image hashes, partition layout, and other prerequisites and refuse on a mismatch before writing.

## Host prerequisites

Required commands: `adb`, `fastboot`, `minisign`, `python3`, `lz4`, `unzip`, `curl`, and `sha256sum`.

You do **not** need the Android SDK or NDK, `avbtool`, `mkbootimg`, or `payload-dumper-go`. Image preparation uses the included scripts, Python, and `lz4`; the display overlays and Toolbox are prebuilt.

**Arch Linux / CachyOS**

```sh
sudo pacman -S --needed android-tools minisign python lz4 unzip curl coreutils
```

**Debian / Ubuntu**

```sh
sudo apt update && sudo apt install adb fastboot minisign python3 lz4 unzip curl coreutils
```

**Fedora**

```sh
sudo dnf install android-tools minisign python3 lz4 unzip curl coreutils
```

**macOS with Homebrew**

```sh
brew install bash android-platform-tools minisign python lz4 unzip curl coreutils
```

Put Homebrew's GNU utilities on `PATH` so the scripts can use `sha256sum` and GNU `stat`:

```sh
export PATH="$(brew --prefix coreutils)/libexec/gnubin:$PATH"
```

**Windows:** use WSL2 with [`usbipd-win`](https://github.com/dorssel/usbipd-win) to pass the Sugar 1's USB device into WSL2 (or boot a Linux live USB and use native USB). From an elevated Windows PowerShell terminal, bind the Sugar 1 once and use `--auto-attach` so it re-attaches automatically across ADB, bootloader, and fastbootd reboots:

```powershell
usbipd list
usbipd bind --busid <BUSID>
usbipd attach --wsl --busid <BUSID> --auto-attach
```

Keep that PowerShell window open during the install (fastboot mode can enumerate under a different USB ID than Android ADB, so bind/attach it too the first time the Sugar 1 enters the bootloader). Run all `scripts/sugar1-install.sh` commands inside WSL2.

## Download the stock OTA (only 1 manual download required)

The guided installer **automatically downloads and SHA-256-verifies** the pinned Odd Solutions LineageOS 24 GSI (`1.75 GB`) during `--prepare`, `Magisk-v31.1.apk` (`10.7 MB`) during `--magisk`, and the upstream Widevine APEX (`4.25 MB`) during `--tweaks`.

The only file you need to download yourself is OneXPlayer's international stock OTA (not redistributed here):

1. **International stock OTA — `otapackage.zip`** *(required manual download)*

   Build `V1.0.10.8.CN.G`, from the **OTA international** folder linked on the [DROIX OneXPlayer Sugar 1 supplier resources page](https://wiki.droix.store/sources/onexplayer-sugar-1-supplier-resources). Do not use the Chinese `1.0.10.4.CN` package.

   - Size: **2,225,415,683 bytes**
   - SHA-256: `19c187cde673f91cc421b9ea18176d751a8d96b38f5a309aea691410e73f63cc`

*(Optional offline copies — otherwise downloaded and verified automatically into `~/sugar1-lineage/downloads/`:)*

2. **LineageOS 24 GSI — `lineage-24.0-20261205-UNOFFICIAL-arm64-gsi.img.tar.gz`**

   Unofficial **Odd Solutions** Android 17 GSI (includes Google Play Store and Google Play Services pre-installed), from the [pinned Odd Solutions arm64 release](https://github.com/ods-releases/arm64/releases/tag/lineage-24.0-20261205-UNOFFICIAL-arm64-gsi). Pass `--gsi FILE` to `--prepare` only if you want to use a local copy.

   - Size: **1,751,721,165 bytes**
   - SHA-256: `2a8bafaddb4f1cbbdf4aab328fc76871d428a3f3519721ae6ee07ca99ea9e650`

3. **Magisk 31.1 — `Magisk-v31.1.apk`**

   From the [official Magisk `v31.1` GitHub release](https://github.com/topjohnwu/Magisk/releases/tag/v31.1). Pass `--magisk-apk FILE` to `--magisk` only if you want to use a local copy.

   - Size: **10,679,283 bytes**
   - SHA-256: `89cefac0a318afa39fb3880c45c87b036c05bc1ebf02a7a715b7f8d7c26ac6e7`

## Install

### 1. Check the host and device

On stock Android, enable Developer Options and USB debugging, connect the Sugar 1, and authorize its ADB connection. Then run:

```sh
scripts/sugar1-install.sh --doctor
```

Fix anything the doctor reports before continuing.

### 2. Prepare the verified flash and stock restore images

This step writes only to your host work directory (`~/sugar1-lineage`). It automatically downloads and verifies the pinned GSI if `--gsi` is omitted:

```sh
scripts/sugar1-install.sh --prepare --ota /path/to/otapackage.zip
```

*(For offline preparation with a local GSI copy, add `--gsi /path/to/lineage-24.0-20261205-UNOFFICIAL-arm64-gsi.img.tar.gz`.)*

It verifies both archives, extracts the stock restore kit, unpacks the pinned raw `system.img`, and prepares `vendor_boot_gsi.img`, `vbmeta_disabled.img`, and `vbmeta_system_disabled.img`. Every prepared output is checked against `release/release.lock`.

The underlying command is `scripts/prepare-images.sh --ota OTA.zip --gsi GSI.tar.gz --out DIR`.

### 3. Unlock the bootloader

This step **wipes userdata**. In Developer Options, enable **OEM unlocking**, then reboot to the bootloader:

```sh
adb reboot bootloader
scripts/sugar1-install.sh --unlock-check
```

Run the exact command printed by the installer. Its schematic form is:

```sh
fastboot oem unlock <ufsno>sxyd
```

Here `<ufsno>` is this unit's own lowercase hexadecimal UFS serial, with no separator before `sxyd`. On the device, use Volume to highlight **UNLOCK THE BOOTLOADER** and Power to confirm. The device wipes userdata and reboots to the setup wizard. Never reuse another unit's token, and do not run the unlock command again after this step.

See [UNLOCK.md](UNLOCK.md) for the complete unlock record, checks, menu behavior, and rejected commands.

### 4. Flash LineageOS 24 on slot B

After the unlock wipe reboots into the stock Android 14 setup wizard, skip through setup, **re-enable Developer Options → USB debugging**, authorize the computer, and run:

```sh
scripts/sugar1-install.sh --flash
```

The guided step first runs `flash-lineage.sh --preflight`, which writes nothing. It then asks you to type **`WIPE`** before running `flash-lineage.sh --apply --wipe-userdata`. The flash uses explicit `_b` partition names only and never switches slots. On first boot it enables the soft keyboard automatically, so the attached gamepad does not prevent typing in setup fields.

Complete the setup wizard. Skip cloud/old-phone restore; it cannot restore the computer backup and can import Android 14 settings into Android 17. Re-enable USB debugging after setup.

The underlying flash command is:

```sh
scripts/flash-lineage.sh --apply \
  --images ~/sugar1-lineage/images \
  --stock ~/sugar1-lineage/stock \
  --wipe-userdata
```

Use the guided command for the installation; the individual command is shown to identify what it runs.

### 5. Install Magisk 31.1 on `init_boot_b` only

```sh
scripts/sugar1-install.sh --magisk
```

*(Pass `--magisk-apk /path/to/Magisk-v31.1.apk` only if you want to use an offline local copy.)*

The installer automatically downloads and verifies `Magisk-v31.1.apk`, installs it, pushes and verifies stock `init_boot.img` at `Download/sugar1-stock-init_boot.img`, **opens Magisk on your Sugar 1**, and watches `Download/` automatically. On the device:

1. Tap **Install**.
2. Tap **Select and Patch a File** and choose `Download/sugar1-stock-init_boot.img`.
3. Tap **Let's Go** and wait for **All done!**.

As soon as Magisk finishes saving the patched file, the installer automatically pulls it, requires an exactly **8 MiB (8,388,608-byte)** image with `ANDROID!` header magic, flashes **only `init_boot_b`**, reboots into Android, and **opens Magisk again**. In Magisk:

1. Open the **Superuser** tab (shield icon).
2. Tap **+**, filter for `shell`, and grant **`com.android.shell`** (Magisk 31.1 does not show a popup prompt).
3. Leave **Zygisk off**.

The installer detects shell root automatically and finishes. The underlying steps are `scripts/install-magisk.sh --prepare` and `scripts/install-magisk.sh --flash-patched --wait-root`, both with `--stock ~/sugar1-lineage/stock`.

### 6. Download, verify, and apply the tweaks, Toolbox, Ghost Galleon launcher, and Widevine L3

```sh
scripts/sugar1-install.sh --tweaks
```

*(Pass `--no-launcher` to keep LineageOS's stock single-screen Quickstep launcher, `--no-gpu` to skip the Adreno driver pair, or `--no-widevine` to skip Widevine L3 DRM.)*

This runs `scripts/fetch-release.sh` to download the `lineage24-20261211-r8` release assets. It verifies the signed manifest with minisign key **`0224D7EC27BFF6A5`** and checks every asset against `release/release.lock`. It then runs `scripts/install-tweaks.sh`, which installs and verifies, in order:

1. Thermal Guard `v1.4`; installation stops if the guard is not running.
2. Prebuilt display overlays, the bottom three-button navigation fix, the permanent `ONEXSUGAR SUGAR 1` device identity module (`sugar-device-identity`), and the lower-panel rotation loop.
3. The pinned Adreno OpenGL `V@0762.49` and Vulkan `v886.6` modules.
4. Toolbox `v26.12.9` and its root helper. The APK digest is pinned in `release/release.lock`; its signing-certificate SHA-256 pin is `2952e9a33020ff2bfbe34e61322552879b16de1f0a10ba35e4875e6b9f208fac`, checked with `apksigner`, `keytool`, or `openssl` when one is available.
5. **[Ghost Galleon](https://github.com/visorcraft/GhostGalleon) `v0.17.4`** (open-source GPL-3.0 dual-screen handheld launcher built specifically with OneXPlayer Sugar 1 support). The APK digest and signing-certificate SHA-256 (`80f3a2a92818d6f27ff8cff955b9ea8708fa05e2a3e16db155a8d793337a7d22`) are verified against `release/release.lock`, installed, and automatically set as the default Home launcher (`android.app.role.HOME`, owning both primary `HOME` on the top display and `SECONDARY_HOME` on the lower display). On first launch on a Sugar 1, Ghost Galleon automatically selects the **One X Sugar** profile (`onex-sugar`), enables the compact battery/clock status pill, and seeds the first row of its Home grid with **Sugar 1 Toolbox**, **Google Play Store**, **Settings**, **Browser**, and **Magisk** (leaving the dock clean for your favorites, and never altering an existing Ghost Galleon layout).
6. **Widevine L3 DRM (`sugar-widevine-l3`)** via `scripts/install-widevine-l3.sh`. Downloads and verifies the commit-pinned upstream Widevine APEX and every extracted payload file against `release/release.lock` (no proprietary binaries are redistributed in this repo), builds the reversible Magisk module, and installs it through a root-owned `0700` staging directory. On first DRM playback after reboot, Android automatically provisions a Widevine L3 certificate into `/data/vendor/mediadrm`, enabling SD streaming playback.

Reboot once so the overlays, device identity, launcher patch, GPU, and Widevine L3 modules load. Then run the read-only check:

```sh
scripts/install-tweaks.sh --check
```

Confirm that both panels are ON, the guard daemon is running, the fan reports duty and RPM, `identity ONEXSUGAR SUGAR 1` is reported, `widevine L3 registered (android.hardware.drm.IDrmFactory/widevine)` is reported, the display/identity/GPU/helper/Widevine modules are present, Toolbox `v26.12.9` is installed, and `launcher com.visorcraft.ghostgalleon installed` / `home com.visorcraft.ghostgalleon` are reported. Open Toolbox from the Ghost Galleon home grid and confirm that its hardware controls respond.

*(You can switch back to the stock Quickstep launcher at any time under **Settings → Apps → Default apps → Home app**.)*

## Return to stock or recover

### Restore the stock Android images

Enter **fastbootd** first (`adb reboot fastboot` from Android, or `fastboot reboot fastboot` from the bootloader). With slot B current in fastbootd, run:

```sh
scripts/flash-lineage.sh --restore-stock \
  --images ~/sugar1-lineage/images \
  --stock ~/sugar1-lineage/stock \
  --keep-userdata
```

This restores the pinned stock system, vendor boot, and vbmeta images without another intentional userdata wipe. It cannot bring back data erased by the unlock or installation. Leave the bootloader unlocked.

For bootloader-only recovery, fastbootd recovery, and slot-B failure cases, follow [LINEAGE.md](LINEAGE.md#restore-recipes).

### Remove Magisk root

```sh
scripts/install-magisk.sh --restore-stock \
  --stock ~/sugar1-lineage/stock
```

This verifies and writes the stock `init_boot.img` to `init_boot_b` only. It removes root without restoring the rest of stock Android.

### Magisk module safe mode

If a module prevents clean booting, Magisk's documented safe-mode route is to hold **Volume Down** while powering on and keep holding it until the boot animation starts. Follow [SETUP.md's Magisk section](SETUP.md#magisk) to remove the bad module, clear the `disable` markers, and check the thermal guard afterward.

## What works and what does not

**Working in the pinned setup**

- **[Ghost Galleon](https://github.com/visorcraft/GhostGalleon) `v0.17.4`** installed and configured as the default dual-screen Home launcher (primary `HOME` + `SECONDARY_HOME`, `onex-sugar` profile + status pill out of the box, Grid Mode and Game Mode across both panels, live screen swap, clean End Session display reclaim, integrated upside-down panel rotation with `scripts/sync-lower-panel-rotation.sh`, and first-run starter Home grid pins for Sugar 1 Toolbox, Play Store, Settings, Browser, and Magisk).
- **Google Play Store and Google Play Services** (pre-installed in the pinned Odd Solutions GSI — sign in with your Google account during setup or in Settings to install and update apps and games).
- **Widevine L3 DRM (`sugar-widevine-l3`)** for SD streaming playback, provisioned automatically on first use and persisted across reboots.
- Both panels and touch on both screens.
- Sensor rotation on the main panel, synchronized lower-panel rotation, bottom three-button navigation, and the soft keyboard with the gamepad attached.
- Permanent `ONEXSUGAR SUGAR 1` device identity (`sugar-device-identity` Magisk module) across reboots.
- Thermal Guard `v1.4`: automatic fan control, fan override at 80 °C, CPU clamping at 103 °C, and power-off at 110 °C.
- Adreno 750 OpenGL ES `V@0762.49` and Vulkan `v886.6`.
- Toolbox `v26.12.9`: zero-RPM Auto (`< 50 °C`) and Quiet (`< 58 °C`) fan curves, bypass charging and charge limit, calibrated Quiet / Balanced / Performance profiles (per-cluster `SG8350P` OPP ceilings, 25-node Qualcomm WALT/`input_boost`/`cpuctl`/`core_ctl`/DDR/LLCC/GPU tuning, and a 3-mode drift guard), RGB lighting (all 20 hardware-verified firmware effects `0x01`–`0x14`), gamepad settings, key mapping, per-app display targeting, display switching, **dual-display Fusion** (`3400×1080` canvas spanning both landscape panels via host `SurfaceControl` layers with touch forwarding), and the floating overlay/recording console.

**Known limitations**

- **No Widevine L1 (HD/4K DRM)** — Widevine L3 (SD streaming) works, while hardware L1 is blocked in Qualcomm TrustZone (`License: Widevine: NO CPZ: NO`, `drm_license_check` failure) because OneXPlayer never licensed Qualcomm Widevine/CPZ or provisioned an L1 keybox on Sugar 1 hardware.
- **No Play Protect / Play Integrity device certification** (unlocked bootloader and unofficial GSI). Normal Google Play Store downloads and updates work out of the box, though apps enforcing strict Play Integrity (such as some banking apps or strict anti-cheat games) may refuse.
- No stock OneX system updates or stock launcher integration.
- Only stock build `V1.0.10.8.CN.G`, the `20261205` Odd Solutions GSI, and slot B are pinned and measured. Slot A is unbootable and has no `system_a`; it is not an available fallback.
