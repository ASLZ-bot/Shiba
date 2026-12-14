#!/system/bin/sh
# Installs optional default config without overwriting user edits.
CONF="/data/adb/shiba-tuning.conf"
if [ ! -f "$CONF" ]; then
  cat > "$CONF" <<'EOF'
# Pixel 8 (shiba) ZRAM & TCP tuning
# Supported ZRAM_ALGO on stock system_dlkm zram.ko: lz4, zstd, lzo-rle
ZRAM_ALGO=lz4
# Recommended for 8 GB RAM Pixel 8: 4096 (4 GiB) or 6144 (6 GiB)
ZRAM_SIZE_MB=4096
SWAPPINESS=60
ENABLE_BBR=1
EOF
  ui_print "- Created default config at $CONF"
else
  ui_print "- Preserved existing config at $CONF"
fi
set_perm "$MODPATH/service.sh" 0 0 0755
