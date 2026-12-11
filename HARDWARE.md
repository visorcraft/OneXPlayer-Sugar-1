# Sugar 1 hardware checklist

## What the chip actually is

The product page calls the processor a Snapdragon G3 Gen 3 and the GPU an Adreno A33. The running chip agrees with the first name and not the second. `ro.soc.model` is `SG8350P`, `ro.board.platform` is `pineapple`, and `socinfo` reports chip id `SGP_LANAI`, feature code `AB`, product code `0x1`, sku `SG_PINEAPPLE-1-AB`. LANAI / pineapple is the Snapdragon 8 Gen 3 die. `SG8350P` is Qualcomm's gaming part on that die, the G3 Gen 3, not the phone part `SM8650`. A public Geekbench result for an ONEXSUGAR SUGAR 1 reports the same CPU name, the same motherboard, Adreno 750, and 14.92 GB of visible RAM.

The eight cores match that bin: 1 Cortex-X4 at 3.30 GHz, 3 Cortex-A720 at 3.15 GHz, 2 Cortex-A720 at 2.96 GHz, 2 Cortex-A520 at 2.27 GHz. The GPU is Adreno 750, table maximum 1050 MHz, not Adreno A33. The phone-bin Hexagon NPU, cellular modem, and cameras are marked off in partial goods (`nsp` `0x1`, `modem` `0x1`, `camera` `0x7f`).

Android sees 15,644,552 kB of RAM, 14.92 GB. That is a 16 GB package after the kernel reservation, which is what the product page lists and what the other Sugar 1's Geekbench row shows. The DRAM chip's own part number was not read. Storage is a Kioxia `THGJFLT2E46BATPB`. The same family is sold as 512 GB UFS 4.0. The userdata filesystem is 453 GB. The fuel gauge reports a design capacity of 5837 mAh. The product page says 5400 mAh. While this unit was on the USB data cable the charger negotiated 5 V at 3 A. That is not a test of the 45 W adapter.

Chips with a live I2C device: two Awinic `AW883xx` speaker amps at `1-0034` and `1-0035`, the Awinic AW8692x linear motor at `0-005a`, and two Hynitron touch controllers (`hyn_ts` at `3-001a` and `4-005a`). The sound card is `pineapple-mtp-snd-card`. USB-C DisplayPort exists as `card0-DP-1` and was disconnected. Drivers for an ST21 NFC controller, an FM tuner, a USB-C analog switch, and camera sensor, flash, OIS, and actuator buses are in the kernel and have no device bound. Those are leftover phone-reference drivers, not parts on this board.

What is on this handheld, how to check it, and what the 2026-12-09 checks found. The unit is one Sugar 1 running LineageOS 24 on slot B. Commands use `adb` with that device selected. A row is **Pass** only when that check exercised the part. **Present** means the driver or service is there and was not pressed, heard, or tagged. **Absent** means Android has no device for it. **Not running** means the block is on the chip and its firmware is on disk, and the processor was not booted. Feature flags from `pm list features` are the GSI's phone list. They are not evidence this handheld has that part. A later check the same day is below the first table. It covers the CPU, the GPU under a live frame, the Hexagon NPU, both panels after a wake, the volume control, and the buttons.

## 2026-12-09 sweep

User apps were force-stopped, the home activity was set to `com.android.launcher3/.uioverrides.QuickstepLauncher`, and the unit was rebooted. After boot: slot `_b`, `sys.boot_completed=1`, home was Quickstep on the top panel and `SecondaryDisplayLauncher` on the lower panel, `show_ime_with_hard_keyboard=1`, serial console shell `stopped`. Both panels drew the launcher (captures were 2160×1080 and 1240×1080, not black).

| Part | How to confirm | 2026-12-09 |
|---|---|---|
| Top panel | `dumpsys SurfaceFlinger --display-id` port 131, id `4630946659972586883`. Native 1080×2160, 60 Hz, HDR types 2 and 3. `screencap -d 4630946659972586883 -p /data/local/tmp/d0.png` | **Pass.** State ON, landscape 2160×1080, rotation 270, brightness about 0.40. Picture was the stock launcher. |
| Lower panel | Port 132, id `4630947229453135236`. Native 1080×1240. `screencap -d 4630947229453135236 -p /data/local/tmp/d1.png` | **Pass.** Landscape 1240×1080, rotation 270. Picture was the secondary launcher. |
| Top touch | `hyn_ts` at `input/ts0`. `getevent -lp` shows `ABS_MT_POSITION` max 1080×2160. Module `hynitron_touch`. | **Pass.** Range matches the 1080×2160 panel. Finger input on the top screen was confirmed by use. |
| Lower touch | `hyn_ts2` at `input/ts1`. Max 1080×1240. | **Pass.** Range matches the 1080×1240 panel. Finger input on the lower screen was confirmed by use. |
| Display rotation | `dumpsys window` `WindowOrientationListener`. Top sensor is type 27 (`device_orientation`). The lower panel has no orientation sensor. | **Pass.** Listener enabled. The follower (`/data/local/tmp/sync-lower-panel-rotation.sh`) locks display 1 to display 0. Upright: top free at rotation 0 (1080×2160) and lower locked at rotation 0 (1080×1240). Landscape lock on the top panel moved the lower panel to 1240×1080, and freeing the top panel returned the lower panel to portrait. |
| GPU | `dumpsys SurfaceFlinger` line `GLES:`. Package `com.qualcomm.qti.gpudrivers.pineapple.api34`. Module `msm_drm`. | **Pass.** Qualcomm Adreno 750, OpenGL ES 3.2 `V@0762.30`, dated 2024-10-18. Vulkan feature level 1, version `4206592`. |
| Gamepad | `getevent -lp` device with `BTN_GAMEPAD`. This unit shows `Microsoft X-Box 360 pad` on `usb-0001:01:00.0-1`. Sticks `ABS_X` `ABS_Y` `ABS_RX` `ABS_RY`, one trigger `ABS_Z` 0–255, hat `ABS_HAT0X/Y`, `BTN_EAST` `BTN_NORTH` `BTN_WEST` `BTN_TL` `BTN_TR` `BTN_SELECT` `BTN_START` `BTN_MODE` `BTN_THUMBL` `BTN_THUMBR`. Module `gamepad_upgrade`. | **Present.** No button or stick was moved during the sweep. Watch a press with `adb shell getevent -l`. |
| Gamepad USB extras | Same USB device `usb-0001:01:00.0-2` also exposes a full alphabetic keyboard, consumer keys, a mouse, and a touch surface whose max is 4096×4096 (not either panel). | **Present.** That keyboard is why `show_ime_with_hard_keyboard` must stay 1. It was 1 after this reboot. |
| Extra keys F22 / F23 | `soc:srbe110301`, `/dev/input/event0` in this sweep, keys `KEY_F22` and `KEY_F23`. | **Present.** Not pressed. |
| Power | `pmic_pwrkey`, `KEY_POWER`. | **Present.** Not pressed. The unit was already on. |
| Volume | `KEY_VOLUMEUP`, `KEY_VOLUMEDOWN`, and `gpio-keys` also has `KEY_MUTE`. `pmic_resin` is a second volume-down. | **Present.** Not pressed. |
| Speaker | `dumpsys audio`. Music stream device `speaker(2)`. | **Present.** Routed to the speaker. Volume index was 2. Nothing was played, so it was not heard. |
| Earpiece path | Audio policy also lists `earpiece(1)`. | **Present.** Not played. A handheld may be using that path as a second output name from the GSI. |
| Microphone | `pm list features` includes `android.hardware.microphone`. Audio policy lists input device types. | **Present.** Nothing was recorded. |
| Fan | `/sys/devices/platform/soc/soc:pwm-fan0/hwmon/hwmon0/`. Modules `pwm_fan` and `max31760_fan`. Read `pwm1`, `fan1_input`. | **Pass.** `pwm1` was 0 and rpm was 0. Writing 80 raised rpm to 2871. `pwm1` was written back to 0. |
| Thermals | `for z in /sys/class/thermal/thermal_zone*; do echo $(cat $z/type) $(cat $z/temp); done` | **Pass.** CPU zones about 39–42°C. Battery `vbat` 4384. GPU zones about 37–38°C. |
| Battery | `dumpsys battery` | **Pass.** Present, health good, level 100, 24.0°C, status full. `AC powered: true`. `USB powered: false` while ADB over USB was up, so the charger is reported as AC. |
| USB data | `dumpsys usb` `connected=true`. ADB session stayed up through the reboot. | **Pass.** `host_connected=false` (the handheld is the gadget, not a USB host). |
| Wi-Fi | `dumpsys wifi` `mWifiInfo` | **Pass.** Radio on. Associated to a saved WPA2 network, 802.11ax, 2412 MHz, RSSI about -49, link score 100, usable. The network name is not recorded here. |
| Bluetooth | `settings get global bluetooth_on` | **Present.** Value was 1. No peer was connected, so a link was not tested. |
| IMU | Bosch `bmi26x` accelerometer and gyroscope. Gyro was read with a two-second `SensorManager` listener at `SENSOR_DELAY_GAME`. | **Pass.** Accelerometer was already sampling for the orientation listener. Gyroscope non-wakeup: resolution 0.001065 rad/s, range 2000 rad/s, minimum delay 2500 µs, 0.9 mA. At rest it delivered 92 samples in 2 seconds, with axes near zero and a peak of 0.012 rad/s. While the device was turned by hand for 15 seconds it delivered 731 samples. The ranges were x −2.60 to 1.79, y −5.76 to 5.04, and z −5.82 to 4.84 rad/s. The peak was 5.82 rad/s, about 334 deg/s. |
| Device orientation | QTI type 27, wakeup and non-wakeup. | **Pass.** The window orientation listener reported `ROTATION_270` while the panels were in that rotation. |
| Hall sensor | ROHM `bu52053nvx`, `qti.sensor.hall_effect`. | **Present.** Not toggled. Fold or open the hinge and watch `dumpsys sensorservice`. |
| Motion extras | Significant motion, step detector, step counter, tilt, stationary detect, motion detect. | **Present.** Registered only. |
| LEDs | `/sys/class/leds`: `red_led`, `green_led`, `blue_led`, `led:flash_*`, `led:torch_*`, `led:switch_*`. | **Present.** Not lit. |
| Vibration | `cmd vibrator_manager synced oneshot 250`, then `logcat` for `haptic_hv`. The old `dumpsys vibrator` name is absent on this image. The service is `vibrator_manager`. | **Pass** for the linear motor. The spec lists 2 rotor motors and 1 linear motor. The linear motor is an Awinic AW8692x at I2C `0-005a`, LED node `/sys/class/leds/aw_vibrator`, input device `aw-haptic-hv`. The node reports `f0 = 1711` and `lra_resistance = 14000`, so the chip has measured an actuator. `vendor.qti.hardware.vibrator.service` is running and writes that node. A 250 ms oneshot set `duration=250`, `index=1`, `activate=1`, `gain=0x5f`, and the driver logged `aw8692x_play_go` then `entered standby` when it stopped. Qualcomm `qcom,hv-haptics` is `disabled` in the device tree and has no bound device. The two rotor motors are not a second input device. Only `aw-haptic-hv` exposes rumble. |
| Camera | The same spec list, then `dumpsys media.camera`. | **Not on this product.** The spec has no camera. The camera HAL reports 0 devices. Flash and torch LED nodes are leftover Qualcomm nodes. The GSI camera feature flag is not a camera. |
| NFC | `dumpsys nfc`. Kernel modules `nxp_nci` and `stm_nfc_i2c` are loaded. | **Absent** to Android. The NFC service was not running. A tag was not read. |
| Fingerprint | The same spec list, then `dumpsys fingerprint`. | **Not on this product.** The spec has no fingerprint reader, and there is no fingerprint service. The GSI feature flag is not a reader. |
| GPS | `dumpsys location` gps provider | **Present.** Provider enabled. No location was delivered in the first minute after boot. |
| Network location | Network and fused providers | **Present.** Enabled. No fix was requested by this sweep. |
| Serial console | `getprop init.svc.console` and `getprop ro.boot.console` | Shell **stopped** (`scripts/disable-serial-console.sh`). Kernel command line still has `ttyMSM0`. The "Serial console enabled" notification was not posted. |
| Sugar Console | `com.oxp.onexconsole` | **Superseded by Toolbox `v26.12.9`.** Stock Android 14 system app; replaced on Lineage by OneXPlayer Sugar 1 Toolbox (installed via `scripts/install-tweaks.sh`), which owns zero-RPM fan curves, power, calibrated performance modes, full 20-effect RGB lighting, gamepad, key mapping, display switching, dual-display Fusion, and overlay/recording without APK patches or SELinux rules. See [SugarConsole.md](SugarConsole.md). |

## Repeat the sweep

```sh
adb shell input keyevent KEYCODE_WAKEUP
adb shell wm dismiss-keyguard
adb shell dumpsys SurfaceFlinger --display-id
adb shell dumpsys input
adb shell getevent -lp
adb shell dumpsys sensorservice
adb shell dumpsys battery
adb shell dumpsys audio
adb shell dumpsys wifi
adb shell dumpsys media.camera
adb shell su -c 'cat /sys/devices/platform/soc/soc:pwm-fan0/hwmon/hwmon0/fan1_input'
```

Do not leave the fan pwm raised. If you write `pwm1` to hear the fan, write the previous value back. `pwm1_enable` was already 1 and `pwm1` was 0 before the pulse above. Note that hwmon numbering can shift across boots or kernels; Thermal Guard `v1.4` and Toolbox `v26.12.9` discover the fan dynamically by matching `name=pwmfan` under `/sys/class/hwmon/hwmon*`.

`pm list features` will keep advertising camera, NFC, fingerprint, compass, light, proximity, and a barometer. Those are the GSI's phone list. This product's spec has no camera and no fingerprint reader. Check the service and the sensor list before treating a flag as hardware.

## Later on 2026-12-09

Same boot, slot `_b`, uptime about 1 hour 6 minutes. The panels were asleep (`mWakefulness=Asleep`, both backlights `bl_power=4`). A window-manager override times user activity out at 10 seconds, so a capture taken after they had gone back to sleep was a black frame. The rows below were taken after `input keyevent KEYCODE_WAKEUP`, while `mWakefulness=Awake`.

| Part | How it was checked | Result |
|---|---|---|
| CPU | `/proc/cpuinfo` part numbers, `scaling_cur_freq` before and during a one-second load on all 8 cores, then the load processes were confirmed gone. | **Pass.** All 8 cores online, governor `walt`. cpu0–1 are Cortex-A520 (`0xd80`), max 2,265,600 kHz. cpu2–4 are Cortex-A720 (`0xd81`), max 3,148,800 kHz. cpu5–6 are Cortex-A720, max 2,956,800 kHz. cpu7 is Cortex-X4 (`0xd82`), max 3,302,400 kHz. Under that load every core sat on its max bin. CPU zones read about 39–46°C. SoC is `SG_PINEAPPLE`, `soc_id` 682. |
| GPU | `dumpsys SurfaceFlinger` GLES line, `/sys/class/kgsl/kgsl-3d0/` clock and busy, both panel captures. | **Pass.** Adreno 750, OpenGL ES 3.2 `V@0762.30`. While the lock screen was up the clock was 231 MHz (the table minimum), busy 13%, table maximum 1050 MHz. Both panel frames were real pixels, so the GPU composited them. `reset_count` was 403 and `ifpc_count` was `0x22B8`. The kernel log had no `kgsl`, `adreno`, or GPU-fault line. No GPU benchmark was run. |
| NPU | Live `remoteproc-cdsp@32300000` status, `dmesg` for `cdsp-loader`, and the bootloader partial-goods table. | **Disabled on every boot.** The stock bootloader table pairs `remoteproc-cdsp` and `qcom,turing` with partial-goods bit `0x100`, and the disabled value it writes is the literal string `no`. The running tree has that string. The `vendor_boot` source tree says `ok`, and the Pineapple MTP overlay does not touch this node, so the bootloader is what turns it off. `cdsp-loader` then logs `cdsp_loader_probe: rproc not found`. There is no CDSP FastRPC device and no Neural Networks service. `CONFIG_OF_OVERLAY` is off, so Android cannot undo the node after boot. Replacing `vendor_boot` or `dtbo` does not stick, because the bootloader runs afterward and writes `no` again. A custom kernel that probed the CDSP anyway was not tried. That probe can hang before Android starts, and a hardware fastboot combo from a black screen was never verified. Patching the bootloader to skip this one node is the other way through, and a bad bootloader image removes fastboot. |
| Top panel | Wake, backlight, `screencap -d 4630946659972586883`. | **Pass.** State ON, portrait 1080×2160, rotation 0. Backlight request 407 of 1023, `bl_power=0`. The frame is the lock screen: 3:34, Wed Dec 9, Charged. `actual_brightness` still reads 0. |
| Lower panel | Wake, backlight, `screencap -d 4630947229453135236`. | **Pass.** State ON, portrait 1080×1240, rotation 0. Backlight request 858 of 2047, `bl_power=0`. The frame is a large clock reading 03 34. `actual_brightness` still reads 0. |
| Gamepad | `getevent -lp` on `Microsoft X-Box 360 pad`. | **Present.** Sticks at rest (`ABS_X` 0, `ABS_Y` -1, `ABS_RX` 0, `ABS_RY` -1, triggers 0, hat 0). No button or stick was moved. The USB `xhci_hcd` interrupt count is large, which means the bus is active. |
| Volume keys | `/proc/interrupts` for `volume_up` and `pmic_resin`. | **Present.** Both counts are 0 since this boot. Neither key was pressed. |
| Volume control | `cmd audio get-stream-volume 3`, then `adj-volume 3 RAISE`, then `LOWER`. | **Pass** for the index. Music stream went 2 → 3 → 2. Max is 15. The stream is not muted, and the policy device is `speaker(2)`. `volume_music_speaker` was 2 at the end. No `state:started` player appeared during the step, so sound leaving the speaker was not confirmed. |
| Power key | `/proc/interrupts` `pmic_pwrkey`. | **Present.** Count is 6 since this boot. The wake in this check was an injected key, so this count is earlier use. |
| Other keys | `getevent -lp`: `gpio-keys` volume-up, `soc:srbe110301` mute and volume, `Gamepad` `KEY_F22` / `KEY_F23`. | **Present.** None of these were pressed. |
| Touch | `/proc/interrupts` `hyn_ts`, `getevent -lp` for `hyn_ts` and `hyn_ts2`. | **Pass.** msmgpio 162 and 164, both named `hyn_ts`, have non-zero counts since boot. Finger input on both screens was confirmed by use. |

## Adreno userspace, later on 2026-12-09

What is running is a pair of Magisk overlays. The vendor image is unchanged.

| API | Module | What `dumpsys` or the library reports |
|---|---|---|
| OpenGL ES | `adreno-xiaomi14` | `V@0762.49`, `GIT@fbaa41a131`, 2026-07-31. Xiaomi 14 houji OS4.0.2.0.XNCCNXM. |
| Vulkan | `adreno-v886` | Build `d19dedb9cd`, 2026-08-12, compiler `E031.52.01.00`, API 1.3.295. Qualcomm `v886.6` for Adreno 7xx. |

Where the files come from is in [SETUP.md](SETUP.md#gpu). The OpenGL set is extracted from the Xiaomi 14 houji recovery ROM `OS4.0.2.0.XNCCNXM`. The Vulkan pack is the upstream `v886.6.zip`. The guide's own GitHub release attaches `adreno-0762.49-xiaomi14.zip` and `adreno-v886.6.zip`, the module trees installed here. Those zips are not in the git tree, and the Xiaomi ROM is not flashed.

`v886.6` has no OpenGL library. The GLES line stays `V@0762.49`, and that is what draws both panels. The pack's `vulkan.adr886.so` is mounted as `/vendor/lib64/hw/vulkan.adreno.so`, with its other libraries renamed `vkb*` and `vk_*` so they do not replace system libraries. The Xiaomi `vulkan.adreno.so` is held beside that module as `vulkan.adreno.so.held`. The vendor package `com.qualcomm.qti.gpudrivers.pineapple.api34` is still `V@0762.30`, dated 2024-10-18. Same 762 branch. Not Turnip, and not an 8 Elite blob. `vendor` was not flashed.

Check it with `dumpsys SurfaceFlinger` (the `GLES:` line) and `strings /vendor/lib64/hw/vulkan.adreno.so` (the `Build Date` line). After the OpenGL overlay was installed, a reboot on slot B left both panels drawing the lock screen. `surfaceflinger` and `vendor.qti.hardware.display.composer` were running. The kernel log had no `kgsl` or `adreno` fault line. A dual-screen WebGL2 3D app later rendered cleanly on this pair with the 3D view on the top panel and the lobby on the lower panel.

The OpenGL builds were timed offscreen with the GPU minimum clock held at 1050 MHz. Three trials each. Lower is faster. The first trial on each boot was slower. The later two are the settled times.

| Work | `V@0762.49` | `V@0762.30` |
|---|---|---|
| Compute, dependent FP32, 2 dispatches | 1.21 s, 0.84 s, 0.82 s | 1.30 s, 0.97 s, 0.87 s |
| Fragment shader, same math, 1080×2160, 4 draws | 1.47 s, 1.05 s, 1.07 s | 1.71 s, 1.12 s, 1.11 s |
| Fragment shader, 48 texture taps, 24 draws | 171 ms, 173 ms, 181 ms | 171 ms, 171 ms, 175 ms |

Both OpenGL builds wrote the same results. The clock stayed at 1050 MHz and the thermal power level stayed 0. On the settled trials `V@0762.49` is about 6–15% faster on the compute loop and about 5% faster on the fragment loop. The texture test is the same. This does not move a 60 Hz frame that already finishes on time, and it does not raise the 1050 MHz cap. Stopping SurfaceFlinger for that run, then starting it again, left the boot animation up. Stopping the animation after that left both panels blank until a reboot. Do not restart SurfaceFlinger to retest a driver.

The same Vulkan compute loop, also at 1050 MHz, wrote one sink value on every build:

| Vulkan driver | Trials |
|---|---|
| `v886.6`, 2026-08-12, API 1.3.295 | 1.86 s, 1.97 s, 1.82 s |
| Ray-Ban Display `v863.1`, 2025-12-24, API 1.3.295 | 1.72 s, 1.77 s, 2.40 s |
| Xiaomi blob, 2026-07-31, API 1.3.128 | 2.10 s, 2.08 s, 1.72 s |

`v886.6` is the one kept. It is the newest Adreno 7xx Vulkan build that came up, and its three trials stayed together. `v863.1` had one fast trial and one slow one. The 8-series packs were not installed.

A dual-screen WebGL2 3D scene (lobby on the lower panel, 3D view on the top panel) was timed for 20 seconds on this pair and again on the vendor `V@0762.30` pair. Both runs were about 60 frames per second. GPU time was 5 ms at the 50th percentile and 8 ms at the 99th on both. Late frames were 0.33% on this pair and 0.67% on the vendor pair. The scene uses WebGL2 (OpenGL ES) while the activity pipeline uses Skia on Vulkan.

Delete both modules and reboot to restore the vendor pair:

```sh
adb shell su -c 'rm -rf /data/adb/modules/adreno-xiaomi14 /data/adb/modules/adreno-v886'
adb reboot
```

To keep the Xiaomi OpenGL driver and return Vulkan to the July 2026 blob, delete `adreno-v886`, move `vulkan.adreno.so.held` back to `system/vendor/lib64/hw/vulkan.adreno.so` inside `adreno-xiaomi14`, and reboot.

## Thermal and lighting details, 2026-12-10

Measured on the same unit after the thermal guard was installed, with `adb shell su -c`. Every check here is a read.

| Part | How to confirm | 2026-12-10 |
|---|---|---|
| Kernel trip points | `for z in /sys/class/thermal/thermal_zone*; do echo "$(cat $z/type): $(for f in $z/trip_point_*_temp; do printf '%s/%s ' "$(cat $f)" "$(cat ${f%_temp}_type)"; done)"; done` | **Pass.** 236 trips over 73 zones: 228 `passive` and 8 `critical`. The 15 `cpu-*` zones first throttle at 95 °C (8 zones), 108 °C (6 zones) or 90 °C (1 zone). The 8 `gpuss-*` zones at 95 °C, the 4 `cpuss-*` zones at 115 °C, `ddr` at 90 °C. All 8 `critical` trips are 145 °C and all are on PMIC zones (`pm8550_tz`, `pm8550b_tz`, `pm8550b_lite_tz`, `pm8550ve_tz`, `pm8550vs_c_tz`, `pm8550vs_d_tz`, `pm8550vs_e_tz`, `pm8550vs_g_tz`), far past the SoC's own range. The kernel throttles the SoC and never halts for it. |
| Phantom zone | `for z in /sys/class/thermal/thermal_zone*; do echo "$(cat $z/type) $(cat $z/temp)"; done` | **Pass.** `cam-flash-therm` reads about 107 °C on a device with no camera flash. Its trips are at 125 °C. It is one reason the thermal guard reads only the 27 `cpu-*`, `gpuss-*` and `cpuss-*` zones. |
| Vendor thermal engine | `getprop init.svc.thermal-engine`; `wc -c /vendor/etc/thermal-engine.conf` | **Pass.** `thermal-engine` is `running`, and its 84-byte config is two comment lines, so it has no rules. No init service has `fan` in its name. |
| Fan while suspended | `dmesg \| grep -i issupend` | **Observed 2026-12-09, not re-checked.** While the device is suspended the `pwm-fan` driver refuses duty writes: `pwm-fan soc:pwm-fan0: Cannot set pwm(255),issupend = 1!`. No software can drive the fan then, the thermal guard included, so the kernel's own throttling is the only protection until the device wakes. |
| Lighting controller | `grep -E "HID_ID\|HID_PHYS" /sys/class/hidraw/hidraw*/device/uevent`; `od -An -tx1 /sys/class/hidraw/hidraw2/device/report_descriptor` | **Pass.** The gamepad's USB device (`1a86:fe00`, `usb-0001:01:00.0-2`) exposes four HID interfaces, `hidraw0` to `hidraw3`. Interface 2, the one whose `HID_PHYS` ends in `input2`, is the RGB controller. Its report descriptor is 34 bytes: one 64-byte input report and one 64-byte output report, with no report ID. A frame is 64 raw bytes written to that node. The node number follows the USB topology; the interface number does not. Swept on hardware on 2026-12-11 (`Toolbox v26.12.8`): firmware implements exactly 20 effects (`0x01`–`0x14`: 12 animated modes, 7 RGB blink modes, and Solid Pink; `0x15`+ produce no effect), plus command bytes `0xFD` (power/brightness) and `0xFE` (custom RGB solid color). |
| Touch-to-panel binding | `cat /vendor/usr/idc/hyn_ts.idc /vendor/usr/idc/hyn_ts2.idc` | **Pass.** Each touchscreen is bound to its panel by an `.idc` file that names the display: `touch.displayId = local:4630946659972586883` for `hyn_ts`, `local:4630947229453135236` for `hyn_ts2`. Android picks the file by device name. On 2026-12-09 a virtual touchscreen created with the name `hyn_ts2` picked up the same binding, with nothing written under `/vendor`. |
| CPU frequency boosts | Sample `cat /sys/devices/system/cpu/cpufreq/policy*/scaling_min_freq` twice a second | **Pass.** The resting minimums are 556800, 614400, 499200 and 672000 kHz, already above the hardware minimums of 364800, 499200, 499200 and 480000. For a fraction of a second at a time the system raises a cluster's minimum towards its maximum: 1248000 was seen on `policy0`, and in one sample `policy0` and `policy2` sat with minimum equal to maximum. Over 24 seconds at idle, 1 sample in 48 showed it. What triggers the boosts was not established. The guard no longer depends on the minimum not being boosted: since v1.2 it clamps to `cpuinfo_min_freq`, the hardware floor, which is present on all four policies (364800, 499200, 499200, 480000 kHz). Measured the same day as root on `policy0`, then restored: writing `scaling_max_freq=364800` while `scaling_min_freq=556800` succeeds and the kernel lowers the minimum to 364800 with it, and writing `scaling_min_freq=1248000` while the cap sits at 364800 is rejected. A boost can therefore no longer lift the clamp, and the release has to put the resting minimum back, because nothing else raises it before a reboot. |

## Performance tuning, device identity, and Geekbench 6.7.1, 2026-12-11

Measured on the same unit after installing `lineage24-20261211-r2` (Thermal Guard `v1.4`, `sugar-device-identity`, Adreno `V@0762.49` + `v886.6`, and Toolbox `v26.12.6` in Performance mode, dual fans at 99% ~8789 RPM) and cold-rebooting with zero manual commands.

Two firmware-behavior findings drove the tuning:

1. **SG8350P hotspot calibration (`Thermal Guard v1.4`):** Under sustained full-speed load with 99% dual fans and 30–34 °C skin temperature, individual per-core hotspot sensors (`cpu-1-2-1`, `cpu-2-1-1`, `cpu-1-0-1`) naturally peak at 94–97 °C while Qualcomm hardware LMH and kernel `step_wise` regulate clocks smoothly. Qualcomm's own `thermal-pause` is 108 °C, `VIRTUAL-*-SHUTDOWN` is 115 °C, and PMIC critical is 145 °C. Guard `v1.3`'s 95 °C band tripped three times mid-benchmark (clamping all 8 cores to 364–499 MHz). Raising the guard's emergency bands to **103 °C** clamp / **110 °C** power-off (3 consecutive samples each, fan override unchanged at 80 °C) eliminated false-positive clamps completely while staying well below Qualcomm's hardware trips.
2. **Qualcomm `pineapple` Performance Mode + boot-order drift guard (`Toolbox v26.12.6`):** In `performance` mode, `sugartoolboxd` applies 15 validated Qualcomm `pineapple` (`perfboostsconfig.xml` `0x00001091`) sysfs tunables across WALT (`sched_fmax_cap`, `sched_max_freq_partial_halt`, `sched_ravg_window_nr_ticks=2`, `sched_min_task_util_for_uclamp=0`, `sched_busy_hysteresis_enable_cpus=255`, `sched_downmigrate=75 75 75`, `sched_upmigrate=85 85 85`, `sched_group_downmigrate=75`, `sched_group_upmigrate=85`), `top-app` (`cpu.uclamp.min=10`, `latency_sensitive=1`), `cpu7` `core_ctl` (`min_cpus=1`, `not_preferred=0`), and DDR/LLCC `bwmon` (`4224000` / `1066000`). Because Qualcomm's `/vendor/bin/init.kernel.post_boot-pineapple_default_2_3_2_1.sh` runs on `sys.boot_completed=1` after Magisk `service.sh` and resets 11 of these 15 nodes, the helper polls three sentinel nodes every 5 seconds in `performance` mode and re-applies all 15 nodes cleanly. Leaving `kgsl-3d0/bus_split=1` and `cpu5–6` Single Boost Thread untouched avoids regressions observed when forcing `bus_split=0` (`-0.7%` Vulkan) or unpausing `cpu5–6`.
3. **Permanent `ONEXSUGAR SUGAR 1` identity (`sugar-device-identity`):** `scripts/fix-device-identity.sh` sets the 12 stock system-side `ro.product.*` properties (`brand=ONEXSUGAR`, `manufacturer=ONEXSUGAR`, `model=SUGAR 1`) via Magisk `system.prop` so both Android and Geekbench (`Model` and `Model ID`) report `ONEXSUGAR SUGAR 1` permanently across reboots.

All runs below used **Geekbench 6.7.1 for Android AArch64**:

| Configuration | Single-Core | Multi-Core | GPU OpenCL | GPU Vulkan | Model / Model ID | Report URLs |
|---|---:|---:|---:|---:|---|---|
| Stock Sugar 1 (`SG8350P`, 3.30 GHz X4, reference) | 2,240 | 7,000 | — | — | `ONEXSUGAR SUGAR 1` | Reference |
| RedMagic 9S Pro (8 Gen 3 Leading, 3.40 GHz X4, reference) | 2,310 | 7,225 | — | — | RedMagic 9S Pro | [CPU 18203280](https://browser.geekbench.com/v6/cpu/18203280) |
| LineageOS 24 baseline (Toolbox `v26.12.5`, guard `v1.3`) | 2,280 | 7,101 | 16,862 | 22,709 | `unknown GSI on ARM64` | [CPU 19582789](https://browser.geekbench.com/v6/cpu/19582789), [OpenCL 7012220](https://browser.geekbench.com/v6/compute/7012220), [Vulkan 7012221](https://browser.geekbench.com/v6/compute/7012221) |
| LineageOS 24 `lineage24-20261211-r2` — cold-boot Run 1 | 2,297 | 7,140 | 17,307 | 22,621 | `ONEXSUGAR SUGAR 1` | [CPU 19582903](https://browser.geekbench.com/v6/cpu/19582903), [OpenCL 7012247](https://browser.geekbench.com/v6/compute/7012247), [Vulkan 7012248](https://browser.geekbench.com/v6/compute/7012248) |
| LineageOS 24 `lineage24-20261211-r2` — settled Run 2 | **2,314** | **7,272** | — | — | `ONEXSUGAR SUGAR 1` | [CPU 19582928](https://browser.geekbench.com/v6/cpu/19582928) |

Across the final cold-boot and settled runs, peak sampled core hotspot stayed at 95.0–95.8 °C, skin temperature stayed at 30–34 °C (CPU) and 32–41 °C (GPU), and Thermal Guard `v1.4` logged 0 clamps. On the settled run, the 3.30 GHz `SG8350P` beat stock Sugar 1 by **+74 SC (+3.3%) / +272 MC (+3.9%)** and edged past the 3.40 GHz RedMagic 9S Pro (**+4 SC / +47 MC**); OpenCL improved **+445 (+2.6%)** over baseline.

### Efficiency profile & Zero-RPM fan calibration (`Toolbox v26.12.7`, `lineage24-20261211-r3`)

Stock Qualcomm kernel `6.1.112-android14-11` manages SoC rail voltages in RPMh/CPR3 firmware with no writable undervolt sysfs. Because dynamic power scales as `P ∝ C·V²·f`, capping each `SG8350P` cluster below its steep upper DVFS voltage knee achieves real hardware voltage reduction safely. Measured on battery (`2.86 W` idle baseline at 20% fan; `99%` fan alone draws `+1.42 W` over `20%`) under a sustained 4-thread CPU compute workload:

| Profile (`Toolbox v26.12.7`) | CPU caps (`p0 / p2 / p5 / p7`, GHz) | GPU / DDR / LLCC (MHz) | Total W | CPU delta W | Work time / Energy | Peak core | Auto fan Zero-RPM threshold |
|---|---|---|---:|---:|---|---:|---|
| **Quiet** (`power_save=1`, `cpu7` WALT-paused) | `1.34 / 1.61 / 1.50 / 1.59` | `366 / 1708 / 600` | **4.39 W** | **1.53 W** (`-81%`) | Ultra-low heat | **49.0 °C** | `0%` below **58 °C** |
| **Balanced** (`power_save=0`) | `1.80 / 2.44 / 2.25 / 2.63` | `680 / 2736 / 806` | **8.78 W** | **5.92 W** (`-25%`) | `1692 ms` (`85%` speed) / **14.86 J** | **67.2 °C** | `0%` below **50 °C** |
| **Performance** (`power_save=0`, uncapped) | `2.27 / 3.15 / 2.96 / 3.30` | `1050 / 4224 / 1066` | **10.74 W** | **7.88 W** (base) | `1436 ms` (`100%` speed) / `15.42 J` | **94.6 °C** | `0%` below **50 °C** |

Live verification on `lineage24-20261211-r3` confirmed `0% / 0 RPM` silent fan operation in Quiet mode at idle (`40.1 °C`) and under a 5-second 2-core load (`42.0 °C`), 10/10 rapid mode switches with concurrent `perf2-hal` touch-boost injection without settle failures, and a 3-mode 5-second drift guard that re-clamps drifted ceilings (`actual > target`) without ever raising a lower Thermal Guard emergency clamp (`actual < target`).
