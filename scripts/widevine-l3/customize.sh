set_perm_recursive "$MODPATH/system/vendor/etc" 0 0 0755 0644 u:object_r:vendor_configs_file:s0
set_perm_recursive "$MODPATH/apex" 0 0 0755 0644 u:object_r:vendor_file:s0
set_perm "$MODPATH/apex/bin" 0 2000 0755 u:object_r:vendor_file:s0
set_perm "$MODPATH/apex/bin/hw" 0 2000 0755 u:object_r:vendor_file:s0
set_perm "$MODPATH/apex/bin/hw/android.hardware.drm-service.widevine" 0 2000 0755 u:object_r:hal_drm_widevine_exec:s0
set_perm "$MODPATH/post-fs-data.sh" 0 0 0755
set_perm "$MODPATH/service.sh" 0 0 0755
