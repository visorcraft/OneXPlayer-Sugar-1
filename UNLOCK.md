# Unlock the bootloader on the OneXPlayer Sugar 1

This page is the complete bootloader unlock record for the OneXPlayer Sugar 1 (model `SUGAR 1`, Android product `pineapple`) running the stock build **V1.0.10.8.CN.G**. For the project overview, see [README.md](README.md); for the step-by-step guided LineageOS 24 installer, see [INSTALL.md](INSTALL.md).

This repository does not redistribute OneXPlayer's OTA, the extracted stock images, the LineageOS GSI, or APKs pulled off the device. Download the OTA and the GSI yourself and verify their hashes before flashing.

The unlock procedure below was derived from the stock ABL (the Android bootloader) inside the matching full OTA, then verified against a locked unit of that build. Confirming the on-device menu **erases userdata**. Back up first.

## What this build is

| | |
|---|---|
| Device | OneXPlayer Sugar 1 / `SUGAR 1` |
| Product | `pineapple` (Snapdragon G3 Gen 3 / `SG8350P`, Snapdragon 8 Gen 3 die) |
| Android | 14, SDK 34 |
| Display id | `V1.0.10.8.CN.G` |
| Incremental | `eng.builde.20251212.105623` |
| Security patch | `2024-12-05` |
| Slots | A/B. On the unit this was checked against, the active slot was **B** and slot A was unbootable. |

The international OTA for this build is the `otapackage.zip` in the DROIX "OTA international" folder linked from the [OneXPlayer Sugar 1 supplier resources](https://wiki.droix.store/sources/onexplayer-sugar-1-supplier-resources) page. Its `post-build-incremental` is `eng.builde.20251212.105623` and its `post-security-patch-level` is `2024-12-05`. Do not flash a Chinese package (`1.0.10.4.CN`) onto an international unit, or the other way around. This guide does not flash that zip. It is the restore image for this build.

`fastboot getvar secure` reports `no` even while the bootloader is locked. That line does not mean the device is unlocked. The lock state is `unlocked: no`, `ro.boot.flash.locked=1`, and `ro.boot.verifiedbootstate=green`.

## Before you start

1. Back up anything you care about. Shared storage, app data you can still read, and the stock OTA above. Unlocking factory-resets the device. System apps that live in the system image come back. Files under `/sdcard` and accounts do not.
2. Charge the device. Leave it on USB.
3. Install a current `fastboot` (platform-tools). The host used here was `37.0.0p1-android-tools`.
4. Enable Developer options, then turn on **OEM unlocking**.
5. Check that the toggle actually registered, from Android:

```sh
adb shell getprop sys.oem_unlock_allowed
```

That must print `1`. Reboot to the bootloader and check the bootloader's own copy:

```sh
adb reboot bootloader
fastboot flashing get_unlock_ability
```

The bootloader must answer `1`. `0` means the toggle is off. In that state the command in the next section is rejected with `Flashing Unlock is not allowed` and nothing is erased. Turn the toggle on, reboot to the bootloader, and read the value again.

Also read the slot, and leave it alone:

```sh
fastboot getvar current-slot
fastboot getvar slot-unbootable:a
fastboot getvar slot-successful:b
```

If slot A is unbootable, do not run `fastboot set_active a`. The device will not boot that slot.

## The command

From the bootloader, read this unit's UFS serial (or run `scripts/sugar1-install.sh --unlock-check` to verify eligibility and print your unit-specific command without writing anything):

```sh
fastboot getvar ufsno
```

The value is lowercase hex, and it is the same string as `fastboot getvar serialno`. It is not the serial `adb devices` prints. The unlock argument is that hex with the four characters `sxyd` stuck on the end, no space between them. Every unit has its own value. Do not reuse one from another Sugar 1.

```sh
fastboot oem unlock <ufsno>sxyd
```

`<ufsno>` is the hex `getvar` just printed, with `sxyd` appended and no separator.

The host packet is `oem unlock` plus that one argument. A bare `fastboot oem unlock`, a trailing space, or `sxyd` alone is rejected with `Invalid Input Parameters` and does not erase anything.

`fastboot` will sit there. The device is showing a menu. It is not wiping yet.

## On the device

The screen shows the stock warning, then two choices:

- `DO NOT UNLOCK THE BOOTLOADER`
- `UNLOCK THE BOOTLOADER`

Volume keys move the highlight. Power confirms the highlighted line. The firmware text is:

> Press the Volume keys to select whether to unlock the bootloader, then the Power Button to continue.

Highlight **UNLOCK THE BOOTLOADER**, then press Power. That is the step that unlocks and erases userdata. The phone reboots into the setup wizard. `fastboot getvar unlocked` then reports `yes`. On the stock system, verified boot then reads `orange`. The Lineage image in [SETUP.md](SETUP.md) does not: its `getprop` reports `ro.boot.flash.locked=1` and `ro.boot.verifiedbootstate=green`, and both of those are wrong. Trust `fastboot getvar unlocked`.

Highlight **DO NOT UNLOCK THE BOOTLOADER** and press Power, or wait for the menu to time out (about a minute), and the bootloader stays locked. You can run the same command again.

If `fastboot` returns before you have pressed anything, read the line it printed. `Invalid Input Parameters` means the argument was not this unit's `ufsno` with `sxyd` added. `Flashing Unlock is not allowed` means OEM unlocking is off. Neither one erases the device.

## Do not run these

These are not part of unlocking this bootloader. Several of them can leave the device unable to boot.

- `fastboot flashing unlock` — not implemented. The bootloader answers `unknown command`.
- `fastboot flashing unlock_critical`
- `fastboot oem unlock-go`
- `fastboot oem edl`
- `fastboot set_active a` when slot A is unbootable
- `fastboot flash`, `erase`, `format`, or `boot` of any image
- relock (`fastboot oem lock ""`) until you intend to wipe again and return to stock
- a generic `pineapple` phone ROM, or a LineageOS GSI, as part of unlocking. There is no Sugar 1 Lineage port in this procedure.

`fastboot oem device-info` and `fastboot getvar all` are safe to read. `oem device-info` reports `Device unlocked: false` until the menu is confirmed.

## Why the argument looks like this

The bootloader registers the command name `oem unlock` (10 bytes). It compares that prefix, then hands the rest of the USB packet to the handler. The handler requires a space in that remainder and compares the bytes after the space with a buffer it built during fastboot startup.

That buffer is filled in two steps:

1. The same `%x` chip serial that `fastboot getvar ufsno` prints.
2. The four characters `sxyd`, appended with no separator.

`yidu` and `sx` are two different constants compared with each other inside the handler. They are not the password. `oem get_unlock_data` is not implemented (`unknown command`).

A packet that is only `oem unlock` leaves an empty remainder, so there is no space and the bootloader answers `Invalid Input Parameters`. That was confirmed on a locked unit of this build. Nothing was erased.

If OEM unlocking is off, the handler prints `Flashing Unlock is not allowed` and returns before the menu. With the ability flag at 1, the menu runs. The erase happens only after Power confirms `UNLOCK THE BOOTLOADER`.

## Commands already tried on a locked unit

These were sent, the device came back to Android, and it was still locked (`flash.locked=1`, verified boot `green`):

| Command | Bootloader reply |
|---|---|
| `fastboot flashing unlock` | `unknown command` |
| `fastboot oem unlock` | `Invalid Input Parameters` |
| `fastboot oem get_unlock_data` | `unknown command` |

The accepted form is `fastboot oem unlock` plus this unit's `ufsno` and the suffix `sxyd`. Confirming the on-screen line `UNLOCK THE BOOTLOADER` is the wipe.

That confirmation was completed on this unit. Afterwards `fastboot getvar unlocked` reported `yes`, and `oem device-info` reported `Device unlocked: true` and `Device critical unlocked: true`. The active slot stayed **B**. Android booted to the setup wizard. No separate `unlock_critical` command was sent.

## Getting back to this stock build

The `super` partition is 7 GiB. Slot B's system, vendor, product, and the other logical images already fill about 4.3 GiB, and leftover snapshot copy-on-write partitions fill the rest. There is no room for a second full Android on slot A. `system_a` and the other slot A logical partitions are not present.

The stock images extracted from this OTA are the restore kit. On this machine they are under the backup taken before unlock, in `stock-images/`. Flash them by the real partition name. `fastboot --slot a` is not enough on this bootloader: it only honors the slot for `boot`. The other partitions have to be named `init_boot_a`, `system_b`, and so on.

Slot A's boot images were written that way and checked in the fastboot log: `boot_a`, `init_boot_a`, `vendor_boot_a`, `dtbo_a`, `vbmeta_a`, `vbmeta_system_a`, and `recovery_a`. The active slot was left on B. Do not `set_active a` until `system_a` exists. It does not.

If a later experiment replaces the running system and fastbootd still answers, write the extracted images back to the slot B logical partitions (`system_b`, `system_ext_b`, `system_dlkm_b`, `product_b`, `vendor_b`, `vendor_dlkm_b`, `odm_b`) and reboot. While Android itself boots, the same zip can also be installed from Settings, System, System Update. Use the international `1.0.10.8.CN.G` package, not the Chinese `1.0.10.4.CN` package.

LineageOS 24 was installed on this unit on 2026-12-09 and booted on slot B. The exact backup, flash, keyboard, and app-restore steps are in [SETUP.md](SETUP.md). The failure cases, the partition allowlist, and the stock restore commands are in [LINEAGE.md](LINEAGE.md). The hardware on this unit, the command that checks each part, and the 2026-12-09 checks are in [HARDWARE.md](HARDWARE.md). What Sugar Console can and cannot do on this image is in [SugarConsole.md](SugarConsole.md). None of those pages include the OTA, the GSI, or the APKs.
