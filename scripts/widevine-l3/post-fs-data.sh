#!/system/bin/sh
mkdir -p /data/vendor/mediadrm
chown 1013:1031 /data/vendor/mediadrm
chmod 0770 /data/vendor/mediadrm
chcon u:object_r:vendor_mediadrm_vendor_data_file:s0 /data/vendor/mediadrm 2>/dev/null || true
