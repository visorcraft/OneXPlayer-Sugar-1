# Sugar Console

`com.oxp.onexconsole`, label **Sugar Console**, version `V1068` (versionCode 1068, minSdk 26, targetSdk 34).

On stock it is an Android 14 system app at `/system_ext/priv-app/OneXConsole/OneXConsole.apk`. On this Lineage GSI it is an ordinary user install in `/data/app`, which is the root of every problem below.

For new installs, Sugar Console is superseded by OneXPlayer Sugar 1 Toolbox (`v26.12.9`, from the sibling `onexplayer-sugar-1-toolbox` repository), installed alongside Thermal Guard `v1.4` by `scripts/install-tweaks.sh` (see [INSTALL.md](INSTALL.md)). It needs neither the APK patch nor the temporary `sugar-console-selinux` module. This document remains as the technical reference for what the stock app did, the mechanism each feature used on stock, and what survives on this image.

## Feature inventory

The running UI has four tabs: **Display**, **Perf**, **Light**, **Gamepad**. The string table also carries an **Overlay** tab and an **App Version** entry; neither appeared in the running UI on this device.

### Display

| Control | Mechanism on stock |
|---|---|
| Big Screen / Small | Switch which panel is primary |
| Switch / Fusion / All merge | Lead-display switching, single-screen modes, dual-screen merge |
| 16:9 / 3:2 / 4:3 / Define | Aspect ratio of the merged or mirrored output |
| Automatic rotation, Screen lock | Per-app rotation and lock |

All of it goes through the vendor dual-display service. The app binds `com.seevision.wm.shell.IDualDisplay`, registers an `IDualDisplayStateListener`, and sends the `com.seevision.wm.action.DUAL_DISPLAY` broadcast. It holds `com.seevision.wm.permission.DUAL_DISPLAY`. The four states it drives are the ones in vendor `etc/displayconfig/display_layout_configuration.xml`: `PRIMARY_MODE` (0), `SECONDARY_MODE` (1), `PRIMARY_ONLY` (2), `SECONDARY_ONLY` (3).

### Perf

| Control | Mechanism on stock |
|---|---|
| Fan switch, Auto / Quiet / Quick | Fan curve presets |
| Fan manual + duty slider | Writes 0–100 to `/sys/class/hwmon/hwmon0/fan1_state` |
| Fan RPM readout | Reads `/sys/class/hwmon/hwmon0/fan1_input` |
| CPU temperature | Reads `/sys/class/thermal/` zones |
| Performance selection: Bat life, Intelligent, Balance, Saving, Normal, Full power | Per-package power profiles, `primary.prof` under `/data/misc/profiles/ref/<package>/` and `/data/misc/profiles/cur/0/<package>/` |
| Bypass Power / Charge separation | Writes `/sys/class/onexsugar/bypass/bypass_mode` |
| Power supply limit | Writes `/sys/class/onexsugar/bypass/max_capacity` |

`setFanDutyCycle(int)` is a plain `FileWriter` on `fan1_state`; there is no vendor service behind it.

### Light

| Control | Mechanism on stock |
|---|---|
| Light on/off | USB |
| Solid Color, colour picker (`rgba(%d,%d,%d,%.3f)`) | USB |
| Effects: Beautiful aurora, Colorful neon, Cyberpunk, Like dream, Monster wakes, Riot of colours, Setting sun, Warm winter sun | USB |
| Presets: Juice, Devil, Mint, Orange, Rainbow, Lollipop, Oxp classic | USB |
| Brightness | USB |

Lighting is **not** sysfs. The app opens a USB device through `UsbManager`, asks for permission with the `action_light_usb_permission_app_zone` intent, then writes frames to `endpointOut` and reads acknowledgements from `endpointIn`. The controller is `1a86:fe00` on `usb-0001:01:00.0-2`, bound as `hidraw2`.

### Gamepad

| Control | Mechanism on stock |
|---|---|
| Mode 1 / Mode 2 | ABXY layout swap |
| Swap, Lock, Manual | Controller form and layout |
| Calibrate, Deadzone, Mouse, XInput / DInput | Stick calibration, deadzone, pointer emulation, input mode |
| Mapping | Key-mapping editor, per-game templates |
| RF (rapid fire), Key Check | Rapid-fire and key test |
| Upgrade | Controller firmware |

Two mechanisms sit behind this:

- **Input interception.** `keymapping.main.MonitorService` calls `InputManagerGlobal.getInstance()` and then `monitorInput(String, int)` to get an `InputChannel`. It reads that channel and rewrites events, which is how remapping and rapid fire work. It needs `MONITOR_INPUT`.
- **Controller firmware.** The app reads `/sys/devices/platform/soc/soc:gamepad_upgrade/gamepad_status`, powers the MCU through `mcu_power_on`, and pushes a `.bin` over USB. The strings `upgrade_failed, can not open device` and `can not find bin file` are its failure paths.

Templates auto-load per game. A runnable in `Q1/c.smali` reads the foreground package name and looks up a key-mapping template for it. The package name comes from `W1/b.smali` method `c()`, logged as `getForegroundAppPackageName5`, which calls the hidden `IActivityManager.getFocusedRootTaskInfo()` and reads `topActivity`. That call is the one this image blocks.

The game list is hardcoded in `W1/b.smali` method `b()`: DraStic, Citra, AnTuTu, Lime3DS, Borked3DS, melonDS, Cemu, Azahar, Aiwu variants, a Tencent title, and HAAK (`com.blingame.haak.onesugar`). An `ApiClient` in `Y1/a.smali` calls `https://app.onexconsole.com/services/v1/emulator` with a path suffix appended.

### Overlay and capture

`FloatingWindowService`, `keymapping.floating.FloatService`, and `FloatingMaskService` draw the in-game overlay and the suspension-window mask, using `SYSTEM_ALERT_WINDOW` and `INTERNAL_SYSTEM_WINDOW`. `ScreenRecordingService` and `ScreenCaptureService` record through MediaProjection, gated by `ScreenCapturePermissionActivity`. A bundled photo picker (`photopicker.MainActivity`, `DisplayMaskService`) supplies overlay images. `MyAccessibilityService` and `SensorService` support the overlay and the rotation logic. `util.BootBroadcastReceiver` starts the monitor service at boot.

## Components

| Type | Name |
|---|---|
| Activity | `MainActivity`, `keymapping.main.KeyMappingActivity`, `lightcontrol.LightControlActivity`, `util.FanCurveActivity`, `factorytesting.GamepadTestActivity`, `photopicker.MainActivity`, `util.ScreenCapturePermissionActivity`, `util.TransparentActivity`, `util.TestActivity` |
| Service | `FloatingWindowService`, `keymapping.floating.FloatService`, `keymapping.main.MonitorService`, `service.FloatingMaskService`, `service.MyAccessibilityService`, `service.ScreenCaptureService`, `service.ScreenRecordingService`, `service.SensorService`, `photopicker.DisplayMaskService` |
| Receiver | `util.BootBroadcastReceiver`, `androidx.profileinstaller.ProfileInstallReceiver` |
| Provider | `androidx.core.content.FileProvider`, `androidx.startup.InitializationProvider` |

## Permissions

| Permission | Protection level on this image | Why the app wants it |
|---|---|---|
| `MANAGE_ACTIVITY_TASKS` | `signature\|recents` | Foreground app detection for per-game templates |
| `MONITOR_INPUT` | `signature\|recents` | Input interception for key mapping |
| `INTERNAL_SYSTEM_WINDOW` | `signature\|recents\|module` | Overlay windows |
| `DEVICE_POWER` | `signature\|role\|module` | Power and performance control |
| `POWER_SAVER` | `signature\|privileged` | Power saving mode |
| `PACKAGE_USAGE_STATS` | `signature\|privileged\|development\|appop\|retailDemo` | Foreground app detection |
| `com.seevision.wm.permission.DUAL_DISPLAY` | not defined on Lineage | Dual-display service |
| `WRITE_SETTINGS`, `SYSTEM_ALERT_WINDOW` | `signature\|appop\|…` | Settings and overlay |

`recents` means "granted to the recents provider". `com.android.launcher3` holds all three `recents` permissions on this device, which is why it works and Sugar Console does not. The priv-app allowlist only grants `privileged`-flagged permissions, so a Magisk priv-app module cannot supply these.

## Why it crashes on this image

1. **Hidden API block.** As a `/data/app` install the app is `domain=app`, so `IActivityManager.getFocusedRootTaskInfo()` is `api=blocked` and linking is denied. The result is `NoSuchMethodError`.
2. **Permission.** With the block lifted, the same call reaches `system_server` and returns `SecurityException: requires android.permission.MANAGE_ACTIVITY_TASKS`. `pm grant` refuses it as "not a changeable permission type".
3. **Deleted API.** `InputManagerGlobal.monitorInput(String, int)` no longer exists in Android 17. No permission or policy setting brings it back.
4. **Power save mode.** Once the app is running, tapping a performance mode calls `PowerManager.setPowerSaveModeEnabled()`, which needs `DEVICE_POWER`, and the process dies.
5. **SELinux.** Even with the UI up, every vendor sysfs node is denied to `untrusted_app_34`.

## The patch

`scripts/patch-sugar-console-crash.sh` applies two changes.

**Foreground detection.** `W1/b.smali` method `c()` caught only `RemoteException`, and its handler rethrew as `RuntimeException`:

```diff
     :catch_0
     move-exception v0

-    goto :goto_0
+    const-string v0, ""
+
+    return-object v0
```

```diff
-.catch Landroid/os/RemoteException; {:try_start_0 .. :try_end_0} :catch_0
+.catch Ljava/lang/Throwable; {:try_start_0 .. :try_end_0} :catch_0
```

`Throwable` rather than `Exception` on purpose: `NoSuchMethodError` is an `Error`, so the app survives the hidden API block too. That is what makes `hidden_api_policy=0` unnecessary. Returning `""` is safe because the callers already handle an empty package name — `Q1/c.smali` checks the template lookup result for null right after the call.

**Power save mode.** Both `setPowerSaveModeEnabled` calls in `FloatingWindowService.q()` become a constant false:

```diff
-    invoke-virtual {p1, v0}, Landroid/os/PowerManager;->setPowerSaveModeEnabled(Z)Z
-
-    move-result p1
+    const/4 p1, 0x0
```

A constant rather than a try/catch because it needs no free register, so it does not depend on the method's `.locals` in a given app version.

```sh
APKTOOL=/path/to/apktool.jar scripts/patch-sugar-console-crash.sh /path/to/OneXConsole.apk
```

The script decodes, patches, rebuilds, signs with the same local key as `scripts/fix-sugar-console-icon.sh`, and installs. apktool 3.0.3 was used, `sha256:dbf930b076c6b9be08d57c449cacefc3bdd6b71ebd59b3066fc0e1f5b14f9423`. The patched APK lands in `~/.local/share/onexplayer-sugar-1/OneXConsole-patched.apk`, outside this repo.

## SELinux

The app runs as `untrusted_app_34` and is denied every vendor node it needs. `scripts/enable-sugar-console-selinux.sh` installs a systemless Magisk module that creates a dedicated type, lets untrusted apps use it, and relabels the six nodes at boot.

The MLS categories are the part that is easy to get wrong. A plain `allow` rule is not enough: an `mlsconstrain` on file writes still denies the app, because the node is `s0` while the app is `s0:c236,c256,c512,c768`. Reads pass and writes do not, so a half-working setup shows a real fan RPM and still refuses to change it. The category comes from the app's uid: `appid = uid - 10000`, category `c(appid & 0xff)`, plus the fixed `c256,c512,c768`.

Two details the script encodes:

- The rules are applied with `magiskpolicy --live` from the module's `service.sh`, not from `sepolicy.rule`. Magisk did not pick that file up on this device.
- Relabelling runs in `service.sh`, not `post-fs-data.sh`. The `onexsugar` bypass driver loads after post-fs-data, and its two nodes were still unlabelled after a boot that used the earlier stage.

Re-run the script after reinstalling Sugar Console: a reinstall can change the uid, and therefore the category.

## What works now

| Feature | Status |
|---|---|
| App opens, all four tabs render | Works |
| Fan RPM readout | Works |
| Fan manual, Auto / Quiet / Quick | Works |
| Bypass Power, charge separation | Works |
| Power supply limit | Works |
| Controller firmware status | Works |
| Lighting | Works, needs the USB permission |
| Gamepad tab controls | All enabled with the controller attached |
| Performance selection | Opens and does not crash; power save mode is not applied |
| Key mapping, rapid fire | Dead: `MonitorService` disabled, `monitorInput` gone from AOSP |
| Per-game template auto-loading | Dead: foreground detection stubbed to `""` |
| Display switching, Fusion, merge, aspect ratios | Dead: `DualDisplayService` never ported |

Display switching fails silently. The app logs `Unable to start service Intent { act=com.seevision.wm.action.DUAL_DISPLAY pkg=com.android.systemui }` and nothing changes. The aspect-ratio buttons collapse the console to its floating buttons and apply nothing.

## Notes

- **The USB grant is memory-only.** After every reboot, open the app and tap OK on "Allow Sugar Console to access Gamepad?". Until then the Light tab is greyed out and lighting does nothing.
- **The controllers can drop off the USB bus.** They did during testing, and the app then greys out the Light tab and the key-mapping controls. Power-cycle the MCU to bring them back:

  ```sh
  adb shell su -c 'echo 0 > /sys/devices/platform/soc/soc:gamepad_upgrade/mcu_power_on; sleep 3; echo 1 > /sys/devices/platform/soc/soc:gamepad_upgrade/mcu_power_on'
  ```

- **Fan Auto writes a duty cycle** rather than handing the fan to the vendor thermal engine: 20% at idle, about 2200 RPM. Watch it under load.
- `hidden_api_policy` stays at its default. It was set to 0 during testing and is not needed.
- `keymapping.main.MonitorService` and `util.BootBroadcastReceiver` stay disabled (`scripts/stop-sugar-console-crash.sh`).
