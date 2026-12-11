# What we did on this Sugar 1

This is the record of the 2026-12-09 backup, unlock, LineageOS 24 install, and app restore on one OneXPlayer Sugar 1. The unlock menu itself is in [UNLOCK.md](UNLOCK.md). What can go wrong, and how to write stock back, is in [LINEAGE.md](LINEAGE.md).

This repository does not ship the files those steps use. OneXPlayer's OTA is their package. The Lineage image is an unofficial Odd Solutions build, fetched from their release and not stored here. The APKs and app data were pulled from the device and are not licensed for redistribution here. Hashes below identify the copies that were used. Obtain your own copies and check them.

The unit was product `pineapple`, model `SUGAR_1`, stock display id `V1.0.10.8.CN.G`. Fastboot `serialno` and `ufsno` are the same lowercase hex value, and they are not the serial `adb devices` prints. The unlock token is that unit's own `ufsno` plus the literal `sxyd`, with no space. Another unit has a different `ufsno`.

Directory names below are inside that backup. They are not files in this git repo.

## Backup, before unlock

The bootloader was still locked. The backup was read-only: no reboot, no unlock, no writes to the device. `adb` was `/usr/bin/adb`, with this device selected. The tree stayed on the machine that took the backup. It is not in this repo.

1. `getprop`, settings (`system`, `secure`, `global`), `pm list packages -f`, `pm list packages -3 -i`, and `dumpsys` for package, account, and wifi. Wifi and account dumps can contain SSIDs and account names. They stayed on that machine.
2. `adb pull /storage/emulated/0` to `storage/internal`. A second pull nested a duplicate under `storage/internal/0`. The restore used the outer tree and skipped `0`.
3. `adb pull` of the public microSD (almost empty) and of `/data/local/tmp`.
4. Every APK path under `/data/app` from `pm list packages -f`, pulled into `apks/<package>/`. Splits were pulled next to `base.apk`. Result: 98 APK pieces, 0 failures.
5. `run-as` tarballs of private data for debuggable packages only. Non-debuggable release apps refuse `run-as`, so private data for them cannot be backed up from a locked user build and they install fresh after a userdata wipe.
6. A later pass pulled system APKs, including OneXConsole and Haak, for reference. Those are Android 14 system apps. They were not installed onto Lineage.

The international OTA zip was already on disk (DROIX "OTA international", incremental `eng.builde.20251212.105623`). It was extracted to `firmware/stock-images/` inside that same backup (39 images plus `SHA256SUMS`). That directory is the stock restore kit. It is not in this repo.

## Unlock

OEM unlocking was on (`sys.oem_unlock_allowed=1`, `fastboot flashing get_unlock_ability` = 1). From the bootloader:

```text
fastboot getvar ufsno
fastboot oem unlock <ufsno>sxyd
```

`<ufsno>` is the hex from `getvar`, with `sxyd` appended and no separator.

The host OKAY only opens the menu. Highlighting **UNLOCK THE BOOTLOADER** and pressing Power wiped userdata and unlocked the bootloader. `fastboot getvar unlocked` then reported `yes`. Critical unlock was true without a separate `unlock_critical` command. The active slot stayed B. `fastboot flashing unlock` is not implemented on this ABL.

## Lineage image

Official Lineage does not publish a GSI, and there is no Sugar device tree. The image that booted was Odd Solutions `lineage-24.0-20261205-UNOFFICIAL-arm64-gsi`, Android 17, SDK 37, security patch 2026-11-01. The archive that was downloaded is 1,751,721,165 bytes:

```text
2a8bafaddb4f1cbbdf4aab328fc76871d428a3f3519721ae6ee07ca99ea9e650  lineage-24.0-20261205-UNOFFICIAL-arm64-gsi.img.tar.gz
```

Inside it, `system.img` is raw ext4, 3,576,279,040 bytes, not EROFS:

```text
16717b5db1d3eaac857254148f6869a81581550ca6e73b7f44cf8772be28ae1e  system.img
```

The stock vendor stayed. Its manifest is target level 8, sepolicy 34.0, and it asks for VNDK 34 and system SDK 34. This GSI publishes system SDK 29 through 37 and ships the VNDK 34 package. Stock `vendor_boot` mounts `product` and `system_ext` on top of the copies inside the GSI, so those two lines were removed from `first_stage_ramdisk/fstab.qcom` and the ramdisk was repacked with `mkbootimg --header_version 4 --ramdisk_type platform` (the tool's default ramdisk type is `none`; this bootloader's table entry is platform). The result was 17,264,640 bytes:

```text
f89e5696cdfa601dd695e9750a4004710f01f6594376362096eb5ac37d5bd8a3  vendor_boot_gsi.img
```

Stock `vbmeta.img` and `vbmeta_system.img` were rewritten with `avbtool` flags 3 (verification and hashtree disabled). `vbmeta_system` kept rollback index `1733356800`. Stock `vbmeta` rollback was already 0.

```text
af9f68513affde24dae8d08ba4ac8026e377c87b780dd07c76da8e6b8371c061  vbmeta_disabled.img
0cc0e831ef7f8db7c4f62df142dbe9db83b9f2691eaacc7936bdbdfbdab660cc  vbmeta_system_disabled.img
```

`super` is 7,516,192,768 bytes and was full except for 1,048,576 bytes. The six `*_b-cow` leftovers summed to 2,871,209,984 bytes. Deleting only those made room to grow `system_b` from 1,882,619,904 to 3,576,279,040, with 1,178,599,424 bytes left. Slot A has no logical system. `set_active a` was not used.

`abl`, `xbl`, `tz`, `hyp`, `uefi`, `aop`, `modem`, `boot`, `init_boot`, `dtbo`, `vendor`, `vendor_dlkm`, and `odm` were not flashed.

## The flash that booted

Battery was 100 percent and on AC. The running system was still slot `_b`, `V1.0.10.8.CN.G`. Every fastboot name was the explicit `_b` partition. `fastboot --slot` is not reliable on this bootloader except for `boot`, which was not flashed.

From the bootloader, `current-slot` `b`, `unlocked` `yes`:

```text
fastboot flash vendor_boot_b vendor_boot_gsi.img
fastboot flash vbmeta_system_b vbmeta_system_disabled.img
fastboot flash vbmeta_b vbmeta_disabled.img
fastboot reboot fastboot
```

Each log line named `vendor_boot_b`, `vbmeta_system_b`, or `vbmeta_b`. Fastbootd then reported `is-userspace: yes` and `current-slot: b`. `fastboot getvar all` was saved before any delete. The cow set was exactly `system_b-cow`, `vendor_b-cow`, `product_b-cow`, `system_ext_b-cow`, `system_dlkm_b-cow`, and `odm_b-cow`.

```text
fastboot delete-logical-partition system_b-cow
fastboot delete-logical-partition vendor_b-cow
fastboot delete-logical-partition product_b-cow
fastboot delete-logical-partition system_ext_b-cow
fastboot delete-logical-partition system_dlkm_b-cow
fastboot delete-logical-partition odm_b-cow
fastboot resize-logical-partition system_b 3576279040
fastboot flash system_b system.img
fastboot -w
fastboot reboot
```

`fastboot flash system_b` printed `Invalid sparse file format at header magic` and then sent the raw image as 14 sparse chunks. All 14 wrote OKAY. `fastboot -w` erased `userdata` and `metadata`. It reported that those partitions were raw and were not auto-formatted, and that there is no `cache` partition. The first boot formatted userdata.

The device came back as USB `18d1:4e11`. Properties at that boot: `ro.build.version.release=17`, `ro.build.version.sdk=37`, `ro.build.flavor=lineage_gsi_arm64-userdebug`, `ro.build.display.id=CP2A.260605.016 release-keys`, `ro.boot.slot_suffix=_b`, `sys.boot_completed=1`. Both panels were on: port 131 at 1080×2160 and port 132 at 1080×1240. The running image later reports `ro.boot.flash.locked=1` and `ro.boot.verifiedbootstate=green`. Those two are wrong. `fastboot getvar unlocked` remains `yes`.

## Keyboard

The gamepad enumerates as a hardware keyboard, so the soft keyboard did not appear and the Wi-Fi password could not be typed. LatinIME was already the default. This GSI has `ro.adb.secure=0`, so ADB connected with no prompt. The commands that fixed it:

```text
adb shell settings put secure show_ime_with_hard_keyboard 1
adb shell ime enable com.android.inputmethod.latin/.LatinIME
adb shell ime set com.android.inputmethod.latin/.LatinIME
```

The readback was `1`. The setting is in userdata. It survives reboot and is cleared by `fastboot -w`, so these commands belong after every wipe. Tap the password field again after they run. The setup wizard's "restore from backup" was skipped. That prompt cannot see this computer's backup.

## Google Play Store and restoring apps

The pinned Odd Solutions GSI (`lineage-24.0-20261205-UNOFFICIAL-arm64-gsi`) ships with **Google Play Store** (`/system/product/priv-app/Phonesky/Phonesky.apk`), **Google Play Services** (`GmsCore`), and **Google Services Framework** pre-installed. Sign in with your Google account during setup (or later under Settings -> Passwords & accounts) to install and update apps from Google Play normally.

If restoring user APKs from a pre-wipe backup, install only directories containing a `base.apk` using `adb install-multiple -r` so split APKs stay together. Do **not** install stock Android 14 system APKs (Settings, SystemUI, framework, `com.android.launcher3`, or `com.google.android.apps.restore`). `com.google.android.gms` and newer built-in Google packages are already present in the GSI and will be refused if overwritten with older stock copies. Debuggable apps backed up via `run-as` can be restored by pushing the tarball to `/data/local/tmp` and extracting with `run-as <package> tar -xf`; non-debuggable apps install fresh. Shared storage restores via `adb push` into `/sdcard/`.

The stock Sugar tools that shipped inside the Android 14 system image are listed below for reference (new installs use OneXPlayer Sugar 1 Toolbox instead of stock Sugar Console):

| Package | Drawer or settings name | Stock path | What it is |
|---|---|---|---|
| `com.oxp.onexconsole` | Sugar Console | `/system_ext/priv-app/OneXConsole/OneXConsole.apk` | Fan, gamepad, and handheld controls. Has a launcher icon. |
| `com.qualcomm.qti.performancemode` | Performance Mode | `/system_ext/priv-app/PerformanceMode/PerformanceMode.apk` | Settings panel (`IA_SETTINGS`), not a launcher icon. |
| `com.qualcomm.qti.powersavemode` | Usable Power Mode | `/system_ext/app/PowerSaveMode/PowerSaveMode.apk` | Settings panel, not a launcher icon. |
| `com.blingame.haak.onesugar` | HAAK | `/system/app/Haak/Haak.apk` | The game. It was a system app, not a `/data/app` package. |
| `local.onexsugar.sugarconsole` | Sugar Console | user shortcut, 49 KB | Shortcut only. Same label as the real app, so the drawer lists Sugar Console twice. Do not install it. |
| `local.onexsugar.haak` | HAAK | user shortcut, 28 KB | Shortcut only. Same label as the game, so the drawer lists HAAK twice. Do not install it. |

Install the real packages with `adb install -r` from the pulled APKs. They are not in this repository. Skip `local.onexsugar.sugarconsole` and `local.onexsugar.haak`. On 2026-12-09 both shortcuts were installed along with the real apps and then removed with `scripts/remove-sugar-console-stub.sh` and `scripts/remove-haak-stub.sh`. Performance Mode and Usable Power Mode show up under Settings if Lineage indexes `com.android.settings.action.IA_SETTINGS`. Screen-mode switching inside Sugar Console still calls stock SystemUI's `DualDisplayService`, which this install does not include.

Lineage has `config_useRoundIcon` true, so a round icon replaces the normal one in the drawer and in Settings. OneXConsole's `android:roundIcon` is the Android Studio robot (`0x7f0f0045`, `mipmap/ic_launcher_round`). The candy artwork is `android:icon` (`0x7f0f0044`, `res/mn.jpg`). The shortcut stub has no round icon, so it already showed the candy and the real app showed the robot. `scripts/fix-sugar-console-icon.sh` points roundIcon at the candy icon, zipaligns, signs with a new local key, and installs. That drops OneXPlayer's certificate. The first run stores the key under `~/.local/share/onexplayer-sugar-1/`; keep that keystore or the next install has to uninstall first. `UsbDataSignalTestApp` (`com.android.usb.testing.debuggertool.datasignal`, a GSI product app) has no other artwork: both of its launcher icons are that same green Android robot, and that is what the drawer shows.

## Legacy Sugar Console notes (superseded by Toolbox)

New installs should use **OneXPlayer Sugar 1 Toolbox** (`v26.12.9`, installed automatically by `scripts/install-tweaks.sh`) instead of stock Sugar Console. Toolbox owns zero-RPM fan curves, bypass charging, charge limit, calibrated Quiet / Balanced / Performance modes, RGB lighting (all 20 firmware effects), gamepad settings, key mapping, display switching, dual-display Fusion, and the overlay/recording console through its root helper daemon with **no APK patching and no SELinux rules**.

The older stock-app workaround scripts (`scripts/patch-sugar-console-crash.sh`, `scripts/stop-sugar-console-crash.sh`, and `scripts/enable-sugar-console-selinux.sh`) remain in this repository only for reference. If you previously installed the temporary `sugar-console-selinux` module, remove it once Toolbox is active:

```sh
scripts/enable-sugar-console-selinux.sh --remove
```

One hardware recovery command remains useful regardless of app: if the built-in USB controllers ever drop off the USB bus, power-cycle the controller MCU as root:

```sh
adb shell su -c 'echo 0 > /sys/devices/platform/soc/soc:gamepad_upgrade/mcu_power_on; sleep 3; echo 1 > /sys/devices/platform/soc/soc:gamepad_upgrade/mcu_power_on'
```

See [SugarConsole.md](SugarConsole.md) for the technical reference of the stock Android 14 app.

## Thermal safety

A freshly flashed LineageOS image has two holes in its thermal handling, and both are closed automatically by `scripts/install-tweaks.sh` (or standalone via `scripts/install-thermal-guard.sh`):

**Nothing drives the fan out of the box** (`fan1_state` boots at 0 and stays there until Thermal Guard or Toolbox takes over). **Nothing powers the device off to protect the SoC if it overheats either.** Every trip point on the CPU, GPU and DDR zones is `passive`, so the kernel throttles and carries on. The only `critical` trips are on eight PMIC zones at 145 °C, far past the SoC's own range. `/vendor/etc/thermal-engine.conf` ships as two comment lines and there is no fan service. The trip points and the other thermal facts are tabulated in [HARDWARE.md](HARDWARE.md#thermal-and-lighting-details-2026-12-10).

```sh
scripts/install-thermal-guard.sh
```

That installs a systemless Magisk module running a small shell daemon and starts it immediately, so there is no reboot needed to be covered. It reads the 27 CPU and GPU thermal zones and acts on the hottest:

| Temperature | Action |
|---|---|
| Below 80 °C | Fan follows a curve, unless a fan controller app is running |
| 80 °C | Fan to 99%, overriding whatever the app wants |
| 103 °C | Every cpufreq policy pinned to its hardware floor, fan to 99% |
| 110 °C | `reboot -p` |

It gets out of the way when Sugar Console is running and takes the fan back when the app stops, rechecking every ten seconds. It also yields to the OneXPlayer Sugar 1 Toolbox helper while that helper's heartbeat keeps advancing, and takes the fan back within about five seconds when the heartbeat stops — at once, on the same poll, when there is no heartbeat file to read at all. `scripts/install-thermal-guard.sh --check` reports what it is doing, and `--remove` uninstalls it.

Three things make it safe to install. It writes only sysfs, never anything under `/vendor`, so removing the module is a complete undo and a bad install cannot stop the device booting. The two upper bands need three consecutive samples before they act, because sensors report garbage while the kernel is still bringing them up — a single ≥95 °C sample was observed 19 seconds into a boot on this unit. And the installer refuses to install unless 77 assertions pass first, over the thresholds, that debounce, baseline refresh, the helper heartbeat, dynamic `pwmfan` discovery and the single-instance check; they run against synthetic temperatures and leave the fan and the cpufreq limits alone, so they are safe on a hot device.

**Version 1.4, 2026-12-11, calibrates the upper thresholds for `SG8350P` and fixes boot-boost baseline poisoning.** Re-run `scripts/install-thermal-guard.sh` to pick it up.

- **Emergency clamp raised from 95 °C to 103 °C and power-off from 105 °C to 110 °C** (3 consecutive samples each; fan override remains 80 °C). Under full-speed sustained load (such as Geekbench 6) with 99% dual fans and ~33–37 °C skin temperature, individual `SG8350P` per-core hotspot sensors naturally sit at 94–97 °C while Qualcomm hardware LMH and kernel `step_wise` regulate clocks smoothly; Qualcomm's own `thermal-pause` is 108 °C, `VIRTUAL-*-SHUTDOWN` is 115 °C, and PMIC critical is 145 °C. In `v1.3`, the 95 °C band tripped three times mid-benchmark and pinned all 8 cores to 364–499 MHz. At 103 °C / 110 °C, zero false-positive clamps occur during normal full-speed loads while emergency protection remains well below Qualcomm's hardware trips.
- **Boot-boost `cpufreq.baseline` entries are validated and refreshed once resting minimums settle.** If the guard starts during a brief boot-time frequency boost where `scaling_min_freq == scaling_max_freq`, the baseline is marked incomplete and refreshed every 10 polls while unclamped until resting minimums (`min < max`) are captured, preventing `minimums not restored` errors after a clamp release.

**Version 1.3, 2026-12-11, closes two durability gaps in 1.2.** Re-run `scripts/install-thermal-guard.sh` to pick it up.

- **Fan control no longer hardcodes `hwmon0`.** The daemon now resolves `/sys/class/hwmon/hwmon*` by `name=pwmfan` (checking `fan1_state` exists and falling back to `hwmon0`), matching how thermal zones are resolved by `type`. `scripts/install-thermal-guard.sh --remove` and `scripts/install-tweaks.sh --check` resolve `pwmfan` the same way.
- **Reinstalling no longer wipes `guard.log` or `cpufreq.baseline`.** `scripts/install-thermal-guard.sh` now updates the four module payload files in place instead of deleting and recreating the module directory, so the bounded 200-line log and resting cpufreq baseline survive every `install-tweaks.sh` run.

**Version 1.2, 2026-12-10, fixes two defects in 1.1.** Re-run `scripts/install-thermal-guard.sh` to pick it up.

- **A frequency boost lifted the 95 °C clamp.** The clamp wrote each policy's `scaling_min_freq` into its `scaling_max_freq`, and Android briefly raises a cluster's minimum during a boost — measured on this unit even at idle, about one sample in 48. For as long as a boost held, the clamp wrote the boosted value into the maximum and lowered nothing, and it could raise a policy that had been clamped correctly a moment earlier. It now pins to `cpuinfo_min_freq`, the hardware floor, and writes the minimum as well as the maximum. Measured as root on `policy0`, then restored: writing the maximum below the resting minimum succeeds and the kernel lowers the minimum with it, and with the cap on the floor a write that would raise the minimum above it is rejected. A boost therefore cannot lift the clamp, and the clamp is re-written on every poll. Releasing puts back both limits the guard captured at start, because nothing else raises a minimum the kernel lowered; a v1.1 baseline restores the maximum and leaves the minimum alone. [HARDWARE.md](HARDWARE.md#thermal-and-lighting-details-2026-12-10) has the measurement.
- **A missing heartbeat made the guard yield the fan to a helper that was not there.** An absent or unreadable heartbeat file counted as one stalled poll, so on the first poll of a boot with no helper running the guard decided the helper owned the fan, logged "fan controller took over" when no controller existed, and left the fan undriven for about five seconds. Nothing is writing that file, so there is no helper to yield to: a missing or non-numeric counter now hands the fan back on the same poll. A counter that is present and has not moved is still a slow helper and still takes five polls. Confirmed on the device by killing the helper: `no fan controller, taking the fan` within one poll, and `fan controller took over` again when the respawn loop brought it back.

**Version 1.1, 2026-12-10, fixes four defects in 1.0.** Re-run `scripts/install-thermal-guard.sh` to pick it up.

- **It did not start on some reboots.** The boot script asked whether the guard was already running by signalling the pid in a file that survives reboots. The next boot reuses that number, and on 2026-12-10 it belonged to an unrelated vendor daemon: the check passed and the guard silently never started. The guard now recognises itself by its command line, the boot script always starts it, and `--check`, `--remove` and the module's own uninstall no longer trust that number. Confirmed across a reboot with the pid file naming `init`.
- **Anything that wrote a higher cap lifted the 95 °C clamp**, such as a mode change in the Toolbox or a restart of its helper, and it stayed lifted until the temperature had fallen below 95 °C and risen again. The minimum is now re-written every second while the clamp is wanted.
- **The restore file published by the Toolbox was trusted without validation.** An empty, truncated or mismatched file would have left the CPU pinned at its minimum until a reboot. Each policy is now released to the published mode, else to the value in force when the guard started, else to its hardware maximum, and the log line says which.
- **A guard that stopped in the middle of a clamp left the CPU pinned** until its next 95 °C event or a reboot, and reinstalling over a clamp did the same. A guard that starts while a clamp is in effect now resumes it and releases it on the first cool poll, and the installer puts the caps back before it replaces the module.

Two by-hand tests cover what the self-test cannot. `--restoretest` runs the clamp, the release and the start-time check against a fake cpufreq tree, for sixteen release cases, four clamp cases and eight start-time cases, and after every release it checks that the main loop's own variables are untouched. Each release is checked for the minimum it puts back as well as for the cap. `--clamptest` clamps the real policies for a moment, puts a cap back by hand, checks that the clamp returns to the hardware floor, releases, and checks that both the cap and the minimum come back. It is refused while a clamp is in effect, so check that `--status` reports `clamped=no` first. Both are run by hand:

```sh
adb shell "su -c 'sh /data/adb/modules/sugar-thermal-guard/guard.sh --restoretest'"
adb shell "su -c 'sh /data/adb/modules/sugar-thermal-guard/guard.sh --clamptest'"
```

The daemon's log is `/data/adb/modules/sugar-thermal-guard/guard.log`. One limit is worth knowing: while the device is suspended the fan driver refuses duty writes, so neither the guard nor the Toolbox can act until it wakes.

## Screen rotation

The main panel's native mode is portrait 1080x2160. Stock Quickstep requests `SCREEN_ORIENTATION_NOSENSOR` because `config_allowRotation` is false at sw540dp, so the default launcher ignores the accelerometer. `scripts/fix-display-overlays.sh` installs a Magisk module that sets that bool true and sets framework `config_allowAllRotations` true. After the reboot on 2026-12-09, both displays requested `SCREEN_ORIENTATION_UNSPECIFIED`, `WindowOrientationListener` was enabled, and the top panel was at rotation 270, which matched the device. `fixed-to-user-rotation` stays off: turning it on for display 0 ignores the live sensor, and turning it on for display 1 blanks that panel.

Ghost Galleon 0.17.1 keeps the top panel on sensor landscape and swaps which panel is the interactive deck when the device is upside down. The lower panel has no orientation sensor, and on this GSI a reverse-landscape request does not turn its picture. `wm user-rotation -d 1 lock N` does. `scripts/sync-lower-panel-rotation.sh` locks display 1 to display 0 for portrait and landscape while the stock launcher is in front. While Ghost Galleon is resumed, landscape 1 or 3 in `/data/local/tmp/gg-panel-rotation` still wins. That file is the path Ghost Galleon already writes for the One X Sugar. The same script installs Magisk `service.d/start-lower-panel.sh`, which starts the loop again on every boot. A userdata wipe removes both, so run the script again after `fastboot -w` once root is back. `scripts/fix-screen-rotation.sh` turns auto-rotate on for the top panel and clears a lock on that panel only. The settings survive reboot and are cleared by a userdata wipe. The overlay module needs Magisk and a reboot.

## Magisk

Root is Magisk 31.1 on `init_boot_b` only. `boot` is not patched. On 2026-12-09 `fastboot getvar unlocked` was `yes` and `current-slot` was `b`, while the running GSI still reported `ro.boot.flash.locked=1` and `ro.boot.verifiedbootstate=green`. Trust the fastboot variables. Do not run the unlock command again. Confirming it wipes userdata.

Magisk 31.1 does not show a root prompt. In the app, open Superuser, tap the add button, filter for `shell`, and grant `com.android.shell` (uid 2000). That grant is policy 2 with no expiry. Check with `adb shell su -c id`. The result is `uid=0(root)`. Zygisk stays off.

A host-side patch of the stock `init_boot.img` booted, and the app then asked for an in-app Direct install because that patch was made outside Android. Direct install rewrote `init_boot_b`. The image now on that partition is 8,388,608 bytes, SHA-256 `f97b7e09a86c5ea9086bbe986a74e32699aaa64953d4a82642b3814717251c64`. The stock image to remove root is the extracted `init_boot.img`, SHA-256 `5e4489c2685ba308ccbba1e16e6ffaab2ee716d783ce89b75375232e86fd123c`, flashed to `init_boot_b` and nowhere else. Neither image is in this repo.

**If a Magisk module ever stops the device booting cleanly, use Magisk safe mode.** Hold **Volume Down** while powering on and keep holding it until the boot animation starts. Magisk then skips every module so Android can boot normally. Two details to remember in safe mode:

- `su` is not on PATH in safe mode. Root is still `/debug_ramdisk/su`.
- Safe mode leaves a `disable` marker in every module directory, and Magisk does not clear it on the next normal boot. Remove the module that caused the loop, then the markers, or every other module stays silently off:

```sh
adb shell /debug_ramdisk/su -c 'rm -rf /data/adb/modules/the-module-that-caused-it'
adb shell /debug_ramdisk/su -c 'rm -f /data/adb/modules/*/disable'
adb reboot
```

After that boot, `adb shell su -c 'ls /data/adb/modules/*'` should show no `disable` file, and `scripts/install-thermal-guard.sh --check` should report the guard running.

## Serial console

The kernel command line includes `console=ttyMSM0`. While `init.svc.console` is `running`, ActivityManager posts the ongoing notification "Serial console enabled / Performance is impacted." `scripts/disable-serial-console.sh` stops that service and installs `/data/adb/post-fs-data.d/disable-serial-console.sh` so the next boot stops it before ActivityManager checks. The bootloader is not changed, and `ro.boot.console` stays `ttyMSM0`. After the 2026-12-09 reboot the service was `stopped` and the notification was gone.

## Navigation buttons

Three-button navigation is the Quickstep taskbar, window type `NAVIGATION_BAR`, not a Ghost Galleon view. Ghost Galleon hides the status bar and leaves that bar alone. `scripts/apply-lineage-fixes.sh` sets `settings secure navigation_mode` to 0, which is that 3-button bar. Gesture navigation is 2 and has no bar to move.

Without the patch, this launcher draws the bar on the side in landscape, because its phone layout ignores the framework switch. The patch is installed on this phone: the bar is the short bottom bar in portrait and landscape. It patches the launcher file from the Lineage image built on 5 December 2026 (`lineage-24.0-20261205-UNOFFICIAL-arm64-gsi`). The script checks that file's identity and stops if the download is a different image, so it does not patch the wrong launcher. Density stays 320. Replacing the launcher apk removes `com.android.launcher3`; the script mounts the patched launcher code only, through the sugar-display module, and that part loads on the next reboot.

## Device identity (`ONEXSUGAR SUGAR 1`)

Because this is a generic `lineage_gsi_arm64` system image, Android's system-side `ro.product.*` properties default to generic Lineage GSI strings rather than the stock Sugar 1 identity (`ONEXSUGAR` / `SUGAR 1`). Benchmarks such as Geekbench construct both `Model` and `Model ID` from `Build.MANUFACTURER + " " + Build.MODEL`.

`scripts/fix-device-identity.sh` (invoked automatically by `scripts/apply-lineage-fixes.sh` and `scripts/install-tweaks.sh`) installs a systemless Magisk module at `/data/adb/modules/sugar-device-identity` whose `system.prop` sets the 12 stock system-side identity properties (`ro.product.{,system.,product.,system_ext.}{brand=ONEXSUGAR,manufacturer=ONEXSUGAR,model=SUGAR 1}`) via Magisk's early `resetprop` pass, persisting permanently across every reboot. Vendor, ODM, DLKM, and bootimage properties (`qti` / `QUALCOMM` / `pineapple`) and `ro.build.display.id` stay untouched. Run `scripts/fix-device-identity.sh --check` to verify or `--remove` to undo.

## Widevine L3 DRM

Stock Sugar 1 ships without a Widevine DRM HAL or VINTF declaration, though its untouched stock Android 14 `/vendor` already includes `hal_drm_widevine` SELinux policy and `android.hardware.drm.IDrmFactory/widevine` service contexts.

`scripts/install-widevine-l3.sh` (invoked automatically by `scripts/install-tweaks.sh` and `scripts/sugar1-install.sh --tweaks`; skip with `--no-widevine`) downloads the commit-pinned upstream `com.google.android.widevine.nonupdatable.apex` (`4,251,648` bytes), verifies both the APEX digest and each extracted payload file (`apex_manifest.pb`, `android.hardware.drm-service.widevine`, `libcrypto.so`) using pure Python without redistributing Google binaries in this repository, and installs the systemless Magisk module `sugar-widevine-l3`:

- Magisk mounts `android.hardware.drm-service.widevine.xml` into `/vendor/etc/vintf/manifest/`.
- `service.sh` bind-mounts the APEX payload tree read-only at `/apex/com.google.android.widevine` (labeled `vendor_file` / `hal_drm_widevine_exec`), bumps `/apex/apex-info-list.xml`'s `mtime` so `servicemanager`'s `libvintf` reloads its cached device manifest cleanly without restarting `servicemanager`, and runs the Widevine AIDL HAL under `u:r:hal_drm_widevine:s0` (`uid=media`, capabilities dropped).
- Verified end-to-end across a cold reboot: Widevine CDM `18.0.0@341910000` (`securityLevel=L3`, `systemId=34137`) provisions a signed Google device certificate into `/data/vendor/mediadrm/IDM1013/L3/`, acquires streaming licenses, and decrypts/decodes CENC-encrypted H.264 streams for SD playback.
- Hardware Widevine L1 is impossible on Sugar 1: even when the HAL loads `/vendor/firmware_mnt/image/widevine.mbn` via `SMCInvoke`, Qualcomm TrustZone rejects initialization (`ICPZLicense_check returned error : 13`, `License: Widevine: NO CPZ: NO`, `drm_license_check : 2405`) because OneXPlayer never licensed Qualcomm Widevine/CPZ or factory-provisioned a Google L1 keybox.

Run `scripts/install-widevine-l3.sh --check` to verify live status or `--remove` to uninstall.

## GPU

`com.adrenotools.driverdownloader` versionName 1.0, versionCode 1, is the current GitHub release tagged `fetcher_v1.2` (`adrenotools_driver_downloader.apk`, 22,213,975 bytes). The tag says 1.2 and the manifest says 1.0. That apk was reinstalled on 2026-12-09. The vendor image still has `com.qualcomm.qti.gpudrivers.pineapple.api34`: Qualcomm Adreno 750, OpenGL ES 3.2 `V@0762.30`, built 2024-10-18. `vendor` was not flashed.

Two Magisk modules are the drivers in use:

| API | Module | Build |
|---|---|---|
| OpenGL ES | `adreno-xiaomi14` | Xiaomi 14 (houji) OS4.0.2.0.XNCCNXM, `V@0762.49`, 2026-07-31 |
| Vulkan | `adreno-v886` | Qualcomm `v886.6` for Adreno 7xx, build `d19dedb9cd`, 2026-08-12, compiler `E031.52.01.00` |

`v886.6` is Vulkan-only. The GLES line stays `V@0762.49`. The panels are drawn with OpenGL ES. Vulkan is what Vulkan apps and the Skia compositor get, and that reports API 1.3.295. The Xiaomi `vulkan.adreno.so` is held next to its module as `vulkan.adreno.so.held` so the two overlays do not both supply that file. The measurements are in [HARDWARE.md](HARDWARE.md). Neither file is in this repo.

The OpenGL libraries come out of the official Xiaomi 14 (houji, China) recovery ROM `OS4.0.2.0.XNCCNXM`:

`https://cdnorg.d.miui.com/OS4.0.2.0.XNCCNXM/houji-ota_full-OS4.0.2.0.XNCCNXM-user-17.0-967212a3b0.zip`

That zip is a full phone OTA, about 6.5 GB. Its `payload.bin` contains an EROFS `vendor` image. The Adreno set is the `lib*adreno*`, `libgsl`, `libllvm-*`, and `hw/vulkan.adreno.so` files under that image's `lib64`. Take those libraries. Do not flash the ROM onto the Sugar.

The Vulkan pack is the GitHub release `v886.6` from [StevenMXZ/Adreno-Tools-Drivers](https://github.com/StevenMXZ/Adreno-Tools-Drivers/releases/tag/v886.6). The asset is `v886.6.zip`, about 15 MB. It is an adrenotools package whose `libraryName` is `vulkan.adr886.so`. Emulator apps load that zip as a per-app driver. On this handheld the same zip is a Magisk module: `vulkan.adr886.so` is mounted as `/vendor/lib64/hw/vulkan.adreno.so`, and the other `.so` files in the zip are mounted beside it under `/vendor/lib64`.

The GitHub release of this guide attaches the two module trees that are installed here. They are release assets, not files in the git tree.

| Asset | SHA-256 | Bytes |
|---|---|---|
| `adreno-0762.49-xiaomi14.zip` | `2f4a50780e6fb3a0f91ea4872a3d7a229b4bf155b8dbd6e0fa3e863a0d86d470` | 34300207 |
| `adreno-v886.6.zip` | `6f1cccbdb9c084159b3b8cb50d31f5f1e9ecef8e5e779dd105aefa9709c4d7ec` | 15574272 |

Each zip has `module.prop` at its root, so `magisk --install-module`, the Magisk app, and `scripts/install-tweaks.sh` install them directly (unpacking each as root into `/data/adb/modules/<module id>` also still works). Install both. `adreno-0762.49-xiaomi14.zip` already keeps the Xiaomi Vulkan library at `vulkan.adreno.so.held`, so `adreno-v886.6.zip` is the Vulkan HAL. See [release/README.md](release/README.md).

Delete both modules and reboot to restore the vendor `V@0762.30` pair:

```sh
adb shell su -c 'rm -rf /data/adb/modules/adreno-xiaomi14 /data/adb/modules/adreno-v886'
adb reboot
```

To keep the Xiaomi OpenGL driver and put its own Vulkan blob back, delete `adreno-v886`, move `vulkan.adreno.so.held` back to `system/vendor/lib64/hw/vulkan.adreno.so` inside `adreno-xiaomi14`, and reboot.

A Turnip zip is an emulator driver loaded inside an app, not a replacement for this system driver. Do not overlay an 8 Elite blob or the emulator packs v744, v757, v777, v786, v837, v840, or v849. Do not restart SurfaceFlinger to retest a driver. A restart after boot leaves the boot animation running, and stopping that animation can leave both panels blank until the next reboot.

## After Lineage boots

For new installations, use the guided release flow in [INSTALL.md](INSTALL.md): `scripts/sugar1-install.sh --tweaks` downloads and verifies the signed release assets, then runs `scripts/install-tweaks.sh` to install Thermal Guard `v1.4`, the prebuilt display overlays, the bottom-navigation launcher patch, the permanent `ONEXSUGAR SUGAR 1` device identity module, the Adreno OpenGL/Vulkan driver modules, and Toolbox `v26.12.9` in one pass.

The manual commands below are the historical 2026-12-09 sequence and remain available for running individual steps one at a time. Do this once, with the phone on USB. Do it again after `fastboot -w`, once Magisk root is back. None of it is part of the flash.

1. Install Magisk 31.1 on `init_boot_b` only, as described above. Grant `com.android.shell` in Superuser. `adb shell su -c id` must print `uid=0(root)`. Leave Zygisk off.
2. From this repo, run:

```sh
scripts/apply-lineage-fixes.sh
```

Pass the pulled OneXConsole apk only when you want its icon fixed:

```sh
scripts/apply-lineage-fixes.sh /path/to/OneXConsole.apk
```

3. Reboot once. The display overlays and the bottom-button launcher patch load on that boot.
4. If Sugar Console is installed, run the three steps in [Making Sugar Console work](#making-sugar-console-work). The first one needs the pulled OneXConsole apk and apktool.
5. Run [Thermal safety](#thermal-safety). Do this whether or not Sugar Console is installed: the fan is unmanaged and there is no shutdown protection without it.

That command selects 3-button navigation, keeps the soft keyboard available, turns auto-rotate on for the top screen, removes the duplicate shortcut stubs, installs the display overlays, patches the launcher so the 3-button bar stays on the bottom, installs the permanent `ONEXSUGAR SUGAR 1` device identity module, stops the serial-console warning across boots, starts the lower-screen rotation loop across boots, and disables the Sugar Console pieces that crash on boot. If shell is not root yet, it applies the keyboard, rotation, and 3-button setting, then stops and prints the grant steps.

The individual scripts remain for one piece at a time: `fix-soft-keyboard.sh`, `fix-screen-rotation.sh`, `fix-display-overlays.sh`, `fix-nav-bar-bottom.sh`, `fix-device-identity.sh`, `disable-serial-console.sh`, `sync-lower-panel-rotation.sh`, `stop-sugar-console-crash.sh`, `patch-sugar-console-crash.sh`, `enable-sugar-console-selinux.sh`, `install-thermal-guard.sh`, `remove-sugar-console-stub.sh`, `remove-haak-stub.sh`, and `fix-sugar-console-icon.sh`.

The hardware checklist is in [HARDWARE.md](HARDWARE.md). The morning sweep passed both panels, the Adreno 750, the fan, Wi-Fi, and the battery, and it only enumerated touch, the gamepad, the speaker, and the buttons. The compositor later that day was moved to the Xiaomi 14 OpenGL userspace `V@0762.49`, with Vulkan on Qualcomm `v886.6` (see [GPU](#gpu)). Touch on both screens was later confirmed by use. A later check the same day passed the CPU under load and both screens after a wake. The Hexagon NPU is switched off on every boot by the bootloader's partial-goods bit `0x100`. Android cannot turn it back on. A custom kernel that ignored that bit was not tried. The gamepad, volume keys, and other buttons were still not pressed. The music-volume index moved and was put back; sound from the speaker was not confirmed.

## A newer Lineage image

Flash the new `system.img` to `system_b` the same way as this one. Leave `boot`, `init_boot_b`, `vendor`, `vendor_dlkm`, `odm`, `dtbo`, and the bootloader partitions alone. Magisk stays installed because it lives on `init_boot_b`. Do not unlock again.

Before rebooting into the new image, delete the patched launcher file the current module is holding:

```sh
adb shell su -c 'rm -f /data/adb/modules/sugar-display/system/system_ext/priv-app/Launcher3QuickStep/oat/arm64/Launcher3QuickStep.odex'
```

If that file is still there, Magisk mounts this image's launcher code over the new one and Quickstep can crash. The keyboard setting, 3-button choice, serial-console stop, lower-screen loop, and Sugar Console component disables stay in userdata and do not need to be redone unless you wiped.

After the new image boots, `scripts/fix-nav-bar-bottom.sh` will refuse to run. It only accepts the launcher file from `lineage-24.0-20261205-UNOFFICIAL-arm64-gsi`: size 34,569,248 bytes, BuildID `353d2e052fd5b631f9c559f8d4bda88a10ec4510`, and four checked instructions inside `createAllWindowParams`, `setTaskbarWindowSize`, `getUiLayoutter`, and `getTaskbarPhoneDimensions`. A new image has a new launcher file, so those offsets and the BuildID in that script have to be found again. Then run `scripts/apply-lineage-fixes.sh` and reboot once. Record the new archive name, size, and SHA-256 in this page and in [LINEAGE.md](LINEAGE.md).

The display overlays, device identity module, lower-screen loop, thermal guard, and Toolbox helper live in `/data/adb/modules` and survive a system-image update; run `scripts/install-tweaks.sh --check` after booting the new image to confirm both panels, the guard daemon (27 zones), device identity, and Toolbox are healthy.

## What is still not the stock handheld

Stock OneX system updates, stock SystemUI's `DualDisplayService` task organizer, and Play Integrity device certification do not ship on an unlocked unofficial GSI. Basic second-panel enumeration, touch, and the vendor thermal fan path stayed because `vendor`, `vendor_dlkm`, and `dtbo` were not replaced.

**OneXPlayer Sugar 1 Toolbox** (in the sibling `onexplayer-sugar-1-toolbox` repository, pinned by digest in `release/release.lock` at `v26.12.9` and installed by `scripts/install-tweaks.sh`) replaces Sugar Console: zero-RPM Auto/Quiet fan curves, power (bypass and charge limit), calibrated Quiet/Balanced/Performance modes (per-cluster `SG8350P` OPP ceilings, 25-node Qualcomm `pineapple` WALT/`input_boost`/`uclamp`/`core_ctl`/`bwmon`/GPU tuning, and a 3-mode 5-second drift guard), RGB lighting (all 20 hardware-verified firmware effects), gamepad settings, key mapping, per-app display targeting, display switching via `cmd device_state`, **dual-display Fusion** (`3400×1080` host-rendered virtual canvas spanning both landscape panels via `fusion-host.jar` `SurfaceControl` layers with touch forwarding), and the floating overlay/recording console — all through a root helper module (`sugar-toolbox-helper`) with no SELinux rules.
