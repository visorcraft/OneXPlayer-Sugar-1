#!/system/bin/sh
MODDIR=${0%/*}
APEX_SRC="$MODDIR/apex"
APEX_DST="/apex/com.google.android.widevine"
BIN="$APEX_DST/bin/hw/android.hardware.drm-service.widevine"
VINTF_XML="/vendor/etc/vintf/manifest/android.hardware.drm-service.widevine.xml"
APEX_INFO="/apex/apex-info-list.xml"
LOG="/data/adb/sugar-widevine-l3.log"

: > "$LOG"
log() {
  echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG"
}

# Ensure Widevine persistent cert storage exists with vendor_mediadrm_vendor_data_file context.
mkdir -p /data/vendor/mediadrm
chown 1013:1031 /data/vendor/mediadrm
chmod 0770 /data/vendor/mediadrm
restorecon -R /data/vendor/mediadrm >/dev/null 2>&1 || \
  chcon -R u:object_r:vendor_mediadrm_vendor_data_file:s0 /data/vendor/mediadrm 2>/dev/null || true

# Label and bind-mount the Widevine APEX tree read-only onto /apex/com.google.android.widevine.
chmod 0755 "$APEX_SRC" "$APEX_SRC/bin" "$APEX_SRC/bin/hw" "$APEX_SRC/lib64"
chmod 0755 "$APEX_SRC/bin/hw/android.hardware.drm-service.widevine"
chmod 0644 "$APEX_SRC/apex_manifest.pb" "$APEX_SRC/lib64/libcrypto.so"
chown 0:0 "$APEX_SRC" "$APEX_SRC/apex_manifest.pb" "$APEX_SRC/lib64" "$APEX_SRC/lib64/libcrypto.so"
chown 0:2000 "$APEX_SRC/bin" "$APEX_SRC/bin/hw" "$APEX_SRC/bin/hw/android.hardware.drm-service.widevine"
chcon -R u:object_r:vendor_file:s0 "$APEX_SRC" 2>/dev/null || true
chcon u:object_r:hal_drm_widevine_exec:s0 "$APEX_SRC/bin/hw/android.hardware.drm-service.widevine" 2>/dev/null || true

mkdir -p "$APEX_DST"
chcon u:object_r:vendor_file:s0 "$APEX_DST" 2>/dev/null || true
if ! grep -q " $APEX_DST " /proc/mounts 2>/dev/null; then
  mount -o bind "$APEX_SRC" "$APEX_DST"
  mount -o remount,ro,bind "$APEX_DST" 2>/dev/null || true
fi

bump_vintf_cache() {
  if [ -f "$APEX_INFO" ]; then
    before=$(stat -c %Y "$APEX_INFO" 2>/dev/null || echo 0)
    touch "$APEX_INFO" 2>/dev/null || true
    after=$(stat -c %Y "$APEX_INFO" 2>/dev/null || echo 0)
    if [ "$before" = "$after" ]; then
      sleep 1
      touch "$APEX_INFO" 2>/dev/null || true
    fi
  fi
}

(
  tries=0
  while [ "$tries" -lt 30 ]; do
    if pidof servicemanager >/dev/null 2>&1 && [ -r "$VINTF_XML" ] && [ -f "$APEX_INFO" ] && [ -x "$BIN" ]; then
      break
    fi
    sleep 1
    tries=$((tries + 1))
  done

  if [ ! -x "$BIN" ] || [ ! -r "$VINTF_XML" ]; then
    log "missing HAL binary or VINTF manifest; aborting"
    exit 0
  fi

  fails=0
  while [ "$fails" -lt 10 ]; do
    if ! pidof android.hardware.drm-service.widevine >/dev/null 2>&1; then
      bump_vintf_cache
      log "starting Widevine AIDL HAL (attempt=$((fails + 1)))"
      su -d -g 1031 -G 1026 -Z u:r:hal_drm_widevine:s0 -t 0 -s "$BIN" 1013 </dev/null >/dev/null 2>&1
      rc=$?
      log "Widevine AIDL HAL exited rc=$rc"
      fails=$((fails + 1))
    fi
    sleep 3
  done
  log "too many restarts ($fails); supervisor stopping"
) </dev/null >/dev/null 2>&1 &
