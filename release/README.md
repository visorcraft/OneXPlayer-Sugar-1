# Release assets

These files are attached to the GitHub release. They are not committed, except
for `release.lock` and `minisign.pub`, which are.

| Asset | SHA-256 | Bytes |
|---|---|---|
| `adreno-0762.49-xiaomi14.zip` | `2f4a50780e6fb3a0f91ea4872a3d7a229b4bf155b8dbd6e0fa3e863a0d86d470` | 34300207 |
| `adreno-v886.6.zip` | `6f1cccbdb9c084159b3b8cb50d31f5f1e9ecef8e5e779dd105aefa9709c4d7ec` | 15574272 |
| `sugar-display-overlays.zip` | `beb7d7934a91f298bdb5008ee4800de22ba52865f05a8f5adff5d4fc3e69bbae` | 8205 |
| `sugar-toolbox-helper-v26.12.9.zip` | `cbb12fd63f62e75c35e09182ad79c24dd848b72145b3fe49b527ebd7f5ba630b` | 213759 |
| `sugar1-toolbox-v26.12.9.apk` | `bc7bf47b6f31ed98426e11809252aec151b20f464bd1fb0d476d8334cc2fc1d5` | 26319443 |
| `ghostgalleon-v0.17.4.apk` | `7fa914b3db1847505ddc019cb503e996707e5a37a4192473d42252aa78d3603e` | 15456449 |

`adreno-0762.49-xiaomi14.zip` is Magisk module `adreno-xiaomi14`: Xiaomi 14 houji `V@0762.49` OpenGL userspace. Its `vulkan.adreno.so` is stored as `vulkan.adreno.so.held` so it does not cover `adreno-v886`.

`adreno-v886.6.zip` is Magisk module `adreno-v886`: Qualcomm `v886.6` Vulkan, build `d19dedb9cd`, 2026-08-12. `vulkan.adr886.so` is already renamed to `system/vendor/lib64/hw/vulkan.adreno.so`.

`sugar-display-overlays.zip` holds the prebuilt `SugarNavbarBottom.apk` and `SugarLauncherRotation.apk` static overlays built by `scripts/fix-display-overlays.sh --build-zip`, so users do not need Android SDK build-tools on their host.

`sugar-toolbox-helper-v26.12.9.zip` and `sugar1-toolbox-v26.12.9.apk` are the prebuilt Magisk helper module and release-signed APK from `OneXPlayer-Sugar-1-Toolbox` `v26.12.9`. The APK signing certificate SHA-256 is `2952e9a33020ff2bfbe34e61322552879b16de1f0a10ba35e4875e6b9f208fac` (`CN=OneXPlayer Sugar 1 Toolbox, O=visorcraft`).

`ghostgalleon-v0.17.4.apk` is the unmodified release-signed APK from [Ghost Galleon `v0.17.4`](https://github.com/visorcraft/GhostGalleon/releases/tag/v0.17.4) (licensed under GPL-3.0; full source code is published at `https://github.com/visorcraft/GhostGalleon`). The APK signing certificate SHA-256 is `80f3a2a92818d6f27ff8cff955b9ea8708fa05e2a3e16db155a8d793337a7d22` (`CN=BlackPearl, O=Visorcraft`). `scripts/install-tweaks.sh` verifies its SHA-256 and signing certificate, installs it after Toolbox, and sets it as the default Home launcher (`android.app.role.HOME`), unless `--no-launcher` is passed.

## How the module zips are installed

Each Magisk module zip (`adreno-0762.49-xiaomi14.zip`, `adreno-v886.6.zip`, and `sugar-toolbox-helper-v26.12.9.zip`) has `module.prop` at its root, which is what the Magisk installer requires, so `magisk --install-module <zip>` and the Magisk app's install from storage both take them. `sugar-toolbox-helper-v26.12.9.zip` also ships `customize.sh` so Magisk marks `sugartoolboxd`, `service.sh`, and `uninstall.sh` executable (`0755`), along with `mouse-interface.jar` and `fusion-host.jar`. `scripts/install-tweaks.sh` verifies every pinned digest (and the APK certificate) against `release.lock`, installs the display overlays from `sugar-display-overlays.zip`, stages the three module zips via `magisk --install-module`, and installs the Toolbox APK. Both GPU zips and the Toolbox helper zip have been verified on the device through `scripts/install-tweaks.sh` and rebooted cleanly.

## What a release pins

`release.lock` is committed and pins, for one device release: the stock and
Lineage build ids, the slot, the three upstream downloads (international stock
OTA, Lineage GSI archive, and Magisk APK), the four prepared flash images and
five stock restore images (including `init_boot.img`) by SHA-256, the six cow
partition names and the snapshot state, the Magisk version, the guard version,
the two GPU zips, the prebuilt display overlays zip, the Toolbox artifacts
(including its APK signing-certificate SHA-256), and the Ghost Galleon launcher
APK (including its signing-certificate SHA-256). `scripts/prepare-images.sh`,
`scripts/install-magisk.sh`, `scripts/fetch-release.sh`,
`scripts/flash-lineage.sh`, `scripts/install-tweaks.sh`, and
`scripts/sugar1-install.sh` source it and refuse to run when a value they need
is empty, so an unpinned input is a refusal rather than a default.

Release artifacts are pinned as a pair: `<base>_zip` is the file name and
`<base>_sha256` its digest. `make-release.sh` signs exactly those files, and
`verify-release.sh` checks a manifest against those pinned digests, so a signed
manifest from an older release fails even when its own files match its own
digests. A manifest entry the lock does not pin, or a pinned artifact the
manifest leaves out, is a refusal.

## Signing

Magisk verifies no publisher signature, so the release carries its own:

```sh
scripts/make-release.sh DIR     # writes and signs SHA256SUMS
scripts/verify-release.sh DIR   # what a user runs before flashing
```

`DIR` has to hold exactly the pinned artifacts, byte for byte, and nothing
else. `release/` also contains committed files, so stage the artifacts in a
directory of their own. `make-release.sh` refuses an unpinned file, a missing
pinned artifact, and bytes the lock does not pin, because all three produce a
release that cannot verify.

Replay is stopped by content, not by a label. `SHA256SUMS` carries
`# release_id=...` and that id is checked against the lock, but every digest in
the manifest is also checked against the one the lock pins for that file, so a
signed manifest from an older release fails on its digests even when its id
still matches.

Verification fails closed: no minisign, no pinned public key, no signature, an
id that does not match, a manifest entry the lock does not pin, a pinned
artifact the manifest leaves out, or one digest that does not match, and
nothing is verified.

The public half is committed as `release/minisign.pub`. The private half is in
neither repository and is encrypted with a password, so signing prompts for it.
The key id `0224D7EC27BFF6A5` belongs in the release notes so a user can
compare it.

## Cutting a release

```sh
stage=$(mktemp -d)
cp release/adreno-0762.49-xiaomi14.zip release/adreno-v886.6.zip \
  release/sugar-display-overlays.zip release/sugar-toolbox-helper-v26.12.9.zip \
  release/sugar1-toolbox-v26.12.9.apk release/ghostgalleon-v0.17.4.apk "$stage/"
MINISIGN_SECRET_KEY=/path/to/release.key scripts/make-release.sh "$stage"
scripts/verify-release.sh "$stage"
gh release create <tag> \
  "$stage"/adreno-0762.49-xiaomi14.zip \
  "$stage"/adreno-v886.6.zip \
  "$stage"/sugar-display-overlays.zip \
  "$stage"/sugar-toolbox-helper-v26.12.9.zip \
  "$stage"/sugar1-toolbox-v26.12.9.apk \
  "$stage"/ghostgalleon-v0.17.4.apk \
  "$stage"/SHA256SUMS "$stage"/SHA256SUMS.minisig
```
