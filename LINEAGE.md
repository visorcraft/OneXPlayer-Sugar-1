# LineageOS on the Sugar 1: what can go wrong, and what has to be true first

This page is the risk and restore record for putting LineageOS 24 (Android 17) on the OneXPlayer Sugar 1. For the guided installation procedure, see [INSTALL.md](INSTALL.md). The unlock procedure is [UNLOCK.md](UNLOCK.md). The commands that were actually run are in [SETUP.md](SETUP.md). This page does not include the stock OTA, the GSI, or any APK.

On 2026-12-09 the procedure below was run on this unit. It booted LineageOS 24 on slot B: Android 17, SDK 37, flavor `lineage_gsi_arm64-userdebug`, display id `CP2A.260605.016 release-keys`, `sys.boot_completed=1`. The bootloader stayed unlocked. The running image reports `ro.boot.flash.locked=1` and `ro.boot.verifiedbootstate=green`. Those two are wrong. Trust `fastboot getvar unlocked`. Both panels came up and were on: port 131 at 1080×2160 and port 132 at 1080×1240. Userdata was erased. The stock images were not written back.

The sizes below were measured on one Sugar 1, product `pineapple`, model `SUGAR_1`, active slot B. Another unit needs its own `getvar` sizes. The partition rules are properties of this bootloader. `adb` and `fastboot` print different serial strings for the same unit. Use the serial each tool prints.

## The worst case

There are five different "worst" outcomes. They are not the same event.

### 1. Fastboot never comes back

The bootloader, trustzone, and hypervisor live in `abl`, `xbl`, `xbl_config`, `tz`, `hyp`, `uefi`, `aop`, and `modem`. This unit reports `Device critical unlocked: true`, so the bootloader will accept a write to those partitions. A bad write there can leave USB with no fastboot and no Android. The stock OTA cannot repair that, because the OTA is applied by a bootloader that is no longer running. No EDL loader for this unit is in the backup.

That is the only outcome on this page that the prepared images cannot undo. The Lineage plan does not flash those partitions. A flash script has to refuse those names even if they are passed by mistake. The extracted `abl.img`, `xbl.img`, `tz.img`, `hyp.img`, `uefi.img`, `aop.img`, and `modem.img` stay in the backup as evidence of the stock bytes. They are not a recovery method once the running copies are overwritten.

### 2. Android will not boot, and fastbootd will not start, but the bootloader still answers

This is the worst outcome the prepared `vendor_boot` can cause. `vendor_boot` holds the first-stage ramdisk. Fastbootd and recovery both come from that ramdisk. A ramdisk that does not start leaves the bootloader's fastboot as the only interface. Logical partitions (`system_b` and the rest of `super`) are not visible there. They become visible again only after a good `vendor_boot_b` is written and the device is rebooted to fastbootd.

The stock file for that write is `vendor_boot.img`, 100,663,296 bytes, SHA-256 `fe7c0d1db4b5611950a885d38210544bfe94990eb4c7aa00da6a264aa30c0aef`. The command, from the bootloader, with slot B still current, is:

```text
fastboot flash vendor_boot_b vendor_boot.img
fastboot reboot fastboot
```

The log line has to say `vendor_boot_b`. On this bootloader `fastboot --slot b flash vendor_boot` does not do that. `has-slot:vendor_boot` is not implemented. Host fastboot then sends the unsuffixed name, and the unsuffixed name hits the current slot. The suffixed name is the one that was verified.

The prepared replacement is 17,264,640 bytes, not 100,663,296. The stock file is padded out to the partition. The replacement is the header, ramdisk, dtb, and bootconfig only. Fastboot can write the shorter image. Its SHA-256 is `f89e5696cdfa601dd695e9750a4004710f01f6594376362096eb5ac37d5bd8a3`. It is a version-4 vendor boot with one platform ramdisk and an empty ramdisk name. The only intended fstab change is the removal of the `product` and `system_ext` mount lines.

### 3. Fastbootd answers, and the logical partitions no longer match the backup

Deleting the six `*_b-cow` partitions and resizing `system_b` rewrites `super` metadata. That metadata is not one of the extracted images. The OTA contains the logical filesystem images, not a raw `super` partition. If a delete or resize leaves metadata that fastbootd cannot open, `system_b` cannot be restored by the commands below until the metadata is repaired. The bootloader can still flash `vendor_boot_b`, `vbmeta_b`, `boot_b`, and the other physical partitions.

This is the failure to capture before it happens. From fastbootd, before any delete:

```text
fastboot getvar all
```

Save that log next to the backup. It is the only record of the live metadata. The sizes measured on this unit, with `snapshot-update-status: none`, were:

| Partition | Bytes |
|---|---|
| `super` | 7,516,192,768 |
| `system_b` | 1,882,619,904 |
| `vendor_b` | 1,364,914,176 |
| `product_b` | 698,187,776 |
| `system_ext_b` | 579,563,520 |
| `vendor_dlkm_b` | 104,898,560 |
| `system_dlkm_b` | 12,324,864 |
| `odm_b` | 1,425,408 |
| `system_b-cow` | 1,462,775,808 |
| `vendor_b-cow` | 517,341,184 |
| `product_b-cow` | 495,087,616 |
| `system_ext_b-cow` | 378,834,944 |
| `system_dlkm_b-cow` | 12,238,848 |
| `odm_b-cow` | 4,931,584 |

There is no `vendor_dlkm_b-cow`. The six cow partitions sum to 2,871,209,984 bytes. After they are deleted, growing `system_b` to the 3,576,279,040-byte Lineage image leaves 1,178,599,424 bytes free in `super`. `system_a` and the other slot A logical partitions do not exist. Do not create them to "have a fallback." There is not enough free space for a second Android, and slot A has no system to boot.

Stop if `getvar` does not show exactly those six `*_b-cow` names, or if `snapshot-update-status` is not `none`. A cow partition that is still an active snapshot is not a leftover.

### 4. The device boots, and it is not the Sugar you have now

A successful Lineage boot without post-install tweaks lacks automatic fan control and emergency shutdown protection (`fan1_state` boots at 0, and kernel SoC trips are `passive`-only). Installing Thermal Guard `v1.4` and OneXPlayer Sugar 1 Toolbox `v26.12.9` via `scripts/sugar1-install.sh --tweaks` closes both gaps and restores zero-RPM fan curves, bypass charging, charge limit, calibrated performance modes, full 20-effect RGB lighting, gamepad controls, key mapping, display switching, and dual-display Fusion. Userdata is erased by design during unlock and flash; back up shared storage beforehand.

That outcome is recoverable. It is also the expected shape of the first boot, not a surprise to discover afterwards.

### 5. A Magisk module stops the device booting cleanly

This one needs Lineage and Magisk already installed, and no flash is involved. On 2026-12-09 a test rule that shut the device down at 30 °C fired on every boot, and the safeguard meant to undo it had written to a file that is read-only at that point in boot. Magisk safe mode is the way out, and it is known to work on this unit: hold volume down while powering on, remove the module over ADB, and clear the markers that safe mode leaves behind. The steps and the two traps are in [SETUP.md](SETUP.md#magisk). No partition is touched, and userdata is kept.

## What is already true, and what is not

The interface check that makes the existing vendor usable:

- `vendor.img` `etc/vintf/manifest_pineapple.xml` is `target-level="8"` and sepolicy `34.0`.
- `vendor.img` `etc/vintf/compatibility_matrix.xml` requires vendor NDK 34 and system SDK 34.
- The Lineage system image publishes system SDK 29 through 37, ships `com.android.vndk.v34.apex`, and its device compatibility matrix accepts sepolicy `34.0`.
- Stock `boot.img` contains `Linux version 6.1.112-android14-11`.

That interface match is what was flashed, and the boot completed. Both panels came up on this Android 14 display HAL. What that boot does not include is listed under "What the first boot is allowed to lack." The measured hardware is in [HARDWARE.md](HARDWARE.md).

The second panel, touch, basic gamepad buttons, and the vendor fan path are in images this plan does not replace:

- `DSI-1`, port 131, SurfaceFlinger `4630946659972586883`, 1080×2160, backlight `panel0-backlight`.
- `DSI-2`, port 132, SurfaceFlinger `4630947229453135236`, 1080×1240, backlight `panel1-backlight`.
- Touch: `hyn_ts` on the main panel (`vendor/usr/idc/hyn_ts.idc`) and `hyn_ts2` on the second (`hyn_ts2.idc`).
- Gamepad events: `vendor_dlkm` module `gamepad_upgrade.ko`, input device `Gamepad`.
- Fans: `pwm-fan.ko` at `hwmon` `fan1_state`, and `max31760_fan.ko` under the vendor thermal engine.

Vendor `etc/displayconfig/display_layout_configuration.xml` and `etc/devicestate/device_state_configuration.xml` name four states: `PRIMARY_MODE` (0), `SECONDARY_MODE` (1), `PRIMARY_ONLY` (2), `SECONDARY_ONLY` (3). Switching between them is `com.seevision.wm.shell.DualDisplayService` in stock SystemUI. OneXConsole calls that service. It does not implement it. A Lineage boot does not include that service. Porting it is work after a boot, not a file in the flash set.

## Account for these before any flash

1. Charge the device. The stock update note for this OTA requires more than 30 percent. A disconnect in the middle of `super` metadata is failure 3 above.
2. Use a USB port that already enumerated this unit. Select that device on every command. `adb devices` and `fastboot devices` can show different serial strings for it. Use the serial the tool you are running prints.
3. Confirm the running system is still slot `_b`, display id `V1.0.10.8.CN.G`, and `sys.boot_completed=1`.
4. Confirm `fastboot getvar unlocked` is `yes` and `current-slot` is `b`.
5. From fastbootd, save `fastboot getvar all` before deleting anything.
6. Check the four prepared files and the stock restore files against the hashes below. Keep them with the backup, outside this repo.
7. Treat anything set up since the unlock wipe as gone once `fastboot -w` runs. Pull shared storage first if it matters. Private app data on this user build cannot be pulled.
8. Decide the abort rules and write them into the command log: refuse any partition that is not in the allowlist, refuse an unsuffixed name, refuse `set_active`, refuse `flashing lock` and `oem lock`.
9. Know the two restore recipes in the next section well enough to run them without this page open. The bootloader screen does not show the commands.

A hardware key combination that forces this unit into fastboot from a black screen was not verified. The verified entries are `adb reboot bootloader` when Android still enumerates, and `adb reboot fastboot` for fastbootd. Volume and Power are how this bootloader's unlock menu is operated. They are not documented here as a recovery combo.

## Allowlist

Bootloader, before fastbootd:

```text
vendor_boot_b
vbmeta_b
vbmeta_system_b
```

Fastbootd:

```text
system_b-cow
vendor_b-cow
product_b-cow
system_ext_b-cow
system_dlkm_b-cow
odm_b-cow
system_b
```

`fastboot -w` erases `userdata` and `metadata`. That is intentional and irreversible.

Restore may also write the stock copies of those same names, and only those names.

## Denylist

Do not flash, erase, or format any of these. Do not "fix" a boot by writing a phone image that shares the name `pineapple`.

```text
abl
xbl
xbl_config
xbl_ramdump
tz
hyp
uefi
uefisecapp
aop
aop_config
modem
bluetooth
dsp
keymaster
cmnlib
devcfg
qupfw
cpucp
imagefv
shrm
pvmfw
boot
init_boot
dtbo
vendor
vendor_dlkm
odm
product
system_ext
system_dlkm
recovery
```

`init_boot` stays on that list except for one case: a Magisk patch of this unit's own stock `init_boot`, written only to `init_boot_b`. `boot` stays untouched. Removing root is `fastboot flash init_boot_b` of the stock `init_boot.img` from the OTA extract. Do not unlock again to do that. Confirming unlock wipes userdata. The running GSI can report `ro.boot.flash.locked=1` and verified boot `green` after the bootloader is already unlocked. `fastboot getvar unlocked` is the value that matters.

Do not `set_active a`. Slot A has boot images and no system. Do not relock. Relocking with the Lineage system or the disabled vbmeta installed is the same class of failure as a bad `abl`: the device will refuse to boot the images that are on it.

`fastboot --slot` is not a substitute for the suffixed name on this bootloader, except for `boot`, which this plan does not flash.

## Prepared files

Lineage system, raw ext4, 3,576,279,040 bytes:

```text
16717b5db1d3eaac857254148f6869a81581550ca6e73b7f44cf8772be28ae1e  system.img
```

Archive it came from, 1,751,721,165 bytes:

```text
2a8bafaddb4f1cbbdf4aab328fc76871d428a3f3519721ae6ee07ca99ea9e650  lineage-24.0-20261205-UNOFFICIAL-arm64-gsi.img.tar.gz
```

That archive is the Odd Solutions build `lineage-24.0-20261205-UNOFFICIAL-arm64-gsi`, Android 17, SDK 37, security patch 2026-11-01. It is not a Sugar device build. Official Lineage does not publish a GSI, and there is no Sugar device tree in this repo.

Prepared boot metadata:

```text
f89e5696cdfa601dd695e9750a4004710f01f6594376362096eb5ac37d5bd8a3  vendor_boot_gsi.img
af9f68513affde24dae8d08ba4ac8026e377c87b780dd07c76da8e6b8371c061  vbmeta_disabled.img
0cc0e831ef7f8db7c4f62df142dbe9db83b9f2691eaacc7936bdbdfbdab660cc  vbmeta_system_disabled.img
```

`vbmeta_disabled.img` is the stock vbmeta with verification flags set to 3 and rollback index 0, which is also the stock vbmeta rollback index. `vbmeta_system_disabled.img` is the stock vbmeta_system with flags 3 and rollback index `1733356800`, the stock value. Both were built with `avbtool` 1.4.0 from the stock images. Flags 3 are `HASHTREE_DISABLED | VERIFICATION_DISABLED`.

## Stock files the restore writes

From `stock-images/SHA256SUMS`, for the partitions a restore is allowed to touch:

```text
6f214fb431f79cf7fc8f292801164e92ad1f231877210e03cbe1e2f8641eab41  system.img
fe7c0d1db4b5611950a885d38210544bfe94990eb4c7aa00da6a264aa30c0aef  vendor_boot.img
a7847a62adf20c30de813e35f6d1016ec93008bbbca3b6b79bcffd6c20a0b0de  vbmeta.img
2d970fc35972172cee4e4e3406c243e3b862b78acfb6966b30723d5017c38e95  vbmeta_system.img
```

`system.img` is 1,882,619,904 bytes, the same size as `system_b` before a resize. The other logical images were not modified by the prepared plan and do not need to be rewritten for a restore. Their hashes are in the same `SHA256SUMS` file if a later mistake does modify them.

The stock images, the four prepared files, and the international OTA zip stay outside this repo, with the backup. The zip is the long way back while Android itself still boots: Settings, System, System Update. Do not use the Chinese `1.0.10.4.CN` package.

## Restore recipes

Run these only after the log shows fastboot is talking to this device and `current-slot` is `b`.

### Bootloader answers, fastbootd does not

```text
fastboot flash vendor_boot_b vendor_boot.img
fastboot reboot fastboot
```

Then use the fastbootd recipe if the system image was also replaced.

### Fastbootd answers

```text
fastboot resize-logical-partition system_b 1882619904
fastboot flash system_b system.img
fastboot reboot bootloader
fastboot flash vendor_boot_b vendor_boot.img
fastboot flash vbmeta_system_b vbmeta_system.img
fastboot flash vbmeta_b vbmeta.img
fastboot reboot
```

The vbmeta files in that recipe are the stock files, with flags 0. They are not `vbmeta_disabled.img` or `vbmeta_system_disabled.img`.

The cow partitions are not recreated. They were unused leftovers. Stock Android on this build booted with them present, and it does not need them recreated to boot again.

Userdata does not come back. The device returns to the setup wizard.

### Slot B has been marked unbootable

Both slots on this unit had retry count 6 before any Lineage flash. Repeated failed boots can mark the active slot unbootable. Slot A is already unbootable and has no system. From the bootloader:

```text
fastboot set_active b
fastboot getvar current-slot
```

Confirm `b` before the restore flashes. Do not set the active slot to A at any point in this recovery.

## First boot setup

Skip the setup wizard's "restore from backup." That prompt is a Google account or old-phone restore. It cannot see the firmware or APK backup on the computer, and it can pull Android 14 settings into this Android 17 system.

The install script turns the soft keyboard on before Wi-Fi is required. If the password field still has no keyboard, run the commands in the next section and tap the field again.

After setup, **Google Play Store and Google Play Services are already pre-installed** in the pinned Odd Solutions GSI — sign in with your Google account to install and update apps normally. If restoring APKs from a pre-wipe backup, install only packages from `/data/app` (`base.apk` trees); do not install stock Android 14 Settings, SystemUI, or framework. Do not install the stock shortcut stubs `local.onexsugar.sugarconsole` and `local.onexsugar.haak` (if present, `scripts/remove-sugar-console-stub.sh` and `scripts/remove-haak-stub.sh` remove them). Only debuggable apps allow `run-as` private-data backup/restore; regular release-signed apps install fresh. Shared storage restores to `/sdcard/`.

## Soft keyboard

The gamepad enumerates as a hardware keyboard (`Gamepad`, source `KEYBOARD`, alphabetic layout from `Generic.kl`). Android's default `show_ime_with_hard_keyboard` is `0`, so LatinIME never appears. The Wi-Fi password field on first boot cannot be typed. LatinIME is already installed at `com.android.inputmethod.latin/.LatinIME`. This GSI has `ro.adb.secure=0`, so ADB connects without a prompt and the installer can fix it before the user needs the keyboard.

`flash-lineage.sh` does this as soon as `sys.boot_completed=1`:

```text
adb shell settings put secure show_ime_with_hard_keyboard 1
adb shell ime enable com.android.inputmethod.latin/.LatinIME
adb shell ime set com.android.inputmethod.latin/.LatinIME
```

A manual flash has to run those commands too. `scripts/fix-soft-keyboard.sh` is the same three commands. The setting lives in userdata. It survives reboot. `fastboot -w` clears it, so the commands belong after every wipe, not as a one-time note. On the 2026-12-09 boot the readback was `show_ime_with_hard_keyboard=1`. Tap the password field again after the command.

The main screen also comes up portrait, and the launcher's `NOSENSOR` request ignores the accelerometer. `scripts/fix-screen-rotation.sh` turns auto-rotate back on without locking an angle. Do not enable `fixed-to-user-rotation`. That ignores the foreground app and blanks the second panel. The lower panel has no orientation sensor, so `scripts/sync-lower-panel-rotation.sh` keeps it on the same rotation as the top panel, including portrait. Magisk starts that loop again after boot. See SETUP.md.

## What the first boot is allowed to lack

- Stock SystemUI's `DualDisplayService` task organizer (basic panel switching via `cmd device_state` and host-rendered dual-display **Fusion** across both landscape panels are both built into OneXPlayer Sugar 1 Toolbox `v26.12.9` without requiring a SystemUI replacement).
- Stock OneXConsole fan curves, performance modes, gamepad remap, lighting, and firmware update. On new installs, OneXPlayer Sugar 1 Toolbox `v26.12.9` (installed by `scripts/install-tweaks.sh` along with Thermal Guard `v1.4`) replaces fan curves, bypass/charge-limit power controls, performance modes, lighting, gamepad settings, key mapping, display switching, dual-display Fusion, and the overlay/recording console without requiring Sugar Console or its temporary SELinux module. Controller firmware upgrade stays out of scope.
- Play Protect / Play Integrity device certification (Google Play Store and Google Play Services are pre-installed and work for installing/updating apps, but an unlocked bootloader with an unofficial GSI will not pass strict Play Integrity checks), the stock launcher integration, and OneX system updates.
- The product-overlay brightness calibration and the stock properties `debug.sf.ignore_hwc_physical_display_orientation` and `vendor.display.override_sensor_builtin_rotation`, unless those are recreated on purpose.

Replacing Lineage `framework.jar`, `services.jar`, or SystemUI with the stock copies is not the port. Those files are in the extracted images for reference. They are not flash payloads.
