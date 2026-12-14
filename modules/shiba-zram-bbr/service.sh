#!/system/bin/sh
MODDIR="${0%/*}"
LOG="/data/adb/shiba-zram-bbr.log"
CONF="/data/adb/shiba-tuning.conf"

# Defaults
ZRAM_ALGO="lz4"
ZRAM_SIZE_MB="4096"
SWAPPINESS="60"
ENABLE_BBR="1"

# shellcheck disable=SC1090
[ -f "$CONF" ] && . "$CONF"

# Wait for Android boot completion
count=0
while [ "$(getprop sys.boot_completed)" != "1" ] && [ "$count" -lt 60 ]; do
  sleep 2
  count=$((count + 1))
done
sleep 5

{
  echo "=== shiba-zram-bbr boot apply $(date) ==="

  # 1. TCP BBR + FQ
  if [ "$ENABLE_BBR" = "1" ] && grep -qw bbr /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null; then
    echo fq > /proc/sys/net/core/default_qdisc 2>/dev/null || true
    echo bbr > /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null || true
    echo "TCP congestion control: $(cat /proc/sys/net/ipv4/tcp_congestion_control)"
  else
    echo "TCP BBR skipped or unavailable."
  fi

  # 2. ZRAM reconfiguration (using stock system_dlkm zram.ko)
  if [ -e /sys/block/zram0/comp_algorithm ]; then
    if grep -qw "$ZRAM_ALGO" /sys/block/zram0/comp_algorithm; then
      CURRENT_ALGO="$(sed -n 's/.*\[\([^]]*\)\].*/\1/p' /sys/block/zram0/comp_algorithm)"
      TARGET_BYTES=$((ZRAM_SIZE_MB * 1024 * 1024))
      CURRENT_BYTES="$(cat /sys/block/zram0/disksize 2>/dev/null || echo 0)"

      if [ "$CURRENT_ALGO" != "$ZRAM_ALGO" ] || [ "$CURRENT_BYTES" != "$TARGET_BYTES" ]; then
        swapoff /dev/block/zram0 2>/dev/null || true
        echo 1 > /sys/block/zram0/reset
        echo "$ZRAM_ALGO" > /sys/block/zram0/comp_algorithm
        echo "$TARGET_BYTES" > /sys/block/zram0/disksize
        mkswap /dev/block/zram0 >/dev/null 2>&1
        swapon /dev/block/zram0 -p 32758 2>/dev/null || swapon /dev/block/zram0
      fi
      echo "ZRAM active: $(cat /sys/block/zram0/comp_algorithm), size=$(cat /sys/block/zram0/disksize) bytes"
    else
      echo "Requested ZRAM_ALGO '$ZRAM_ALGO' not supported: $(cat /sys/block/zram0/comp_algorithm)"
    fi
  else
    echo "/sys/block/zram0 not found."
  fi

  echo "$SWAPPINESS" > /proc/sys/vm/swappiness 2>/dev/null || true
  echo "swappiness: $(cat /proc/sys/vm/swappiness 2>/dev/null)"
} > "$LOG" 2>&1
