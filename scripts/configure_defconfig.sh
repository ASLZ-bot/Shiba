#!/usr/bin/env bash
set -euo pipefail

: "${WORK_DIR:?WORK_DIR is required}"
: "${KERNEL_DIR:?KERNEL_DIR is required}"
: "${OUT_DIR:?OUT_DIR is required}"
: "${CLANG_DIR:?CLANG_DIR is required}"

ENABLE_SUSFS="${ENABLE_SUSFS:-true}"
ENABLE_KPM="${ENABLE_KPM:-true}"
ENABLE_BBG="${ENABLE_BBG:-true}"
ENABLE_REKERNEL="${ENABLE_REKERNEL:-true}"
ENABLE_BBR="${ENABLE_BBR:-true}"
LTO_MODE="${LTO_MODE:-none}"

log() { printf '\n==> %s\n' "$*"; }

export PATH="$CLANG_DIR/bin:$PATH"
cd "$KERNEL_DIR"

DEFCONFIG="arch/arm64/configs/gki_defconfig"
CFG_TOOL="$KERNEL_DIR/scripts/config"
chmod +x "$CFG_TOOL"

UPSTREAM_SHA="$(cat "$WORK_DIR/upstream_sha.txt")"
KMI_GEN="$(cat "$WORK_DIR/kmi_gen.txt")"
CUSTOM_SUFFIX="$(printf '%s' "${CUSTOM_SUFFIX:-}" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//; s/^-//')"
if [ -n "$CUSTOM_SUFFIX" ]; then
  if ! printf '%s' "$CUSTOM_SUFFIX" | grep -Eq '^[A-Za-z0-9._+-]+$'; then
    echo "[ERROR] Invalid CUSTOM_SUFFIX '$CUSTOM_SUFFIX' (allowed: A-Z, a-z, 0-9, ., _, +, -)" >&2
    exit 1
  fi
  LOCALVER="-android14-${KMI_GEN}-${CUSTOM_SUFFIX}"
else
  LOCALVER="-android14-${KMI_GEN}-g${UPSTREAM_SHA}"
fi

log "Updating $DEFCONFIG (LOCALVERSION=${LOCALVER})"

# Keep authentic GKI release naming and prevent auto -dirty/+ suffix
"$CFG_TOOL" --file "$DEFCONFIG" --set-str LOCALVERSION "$LOCALVER"
"$CFG_TOOL" --file "$DEFCONFIG" --disable LOCALVERSION_AUTO

# Allow reusing stock system_dlkm GKI modules (signed with Google's build key)
# without triggering -EACCES on protected exports, while keeping struct module ABI intact.
"$CFG_TOOL" --file "$DEFCONFIG" --disable MODULE_SIG_PROTECT

# Base mount/filesystem options for SukiSU + SUSFS
"$CFG_TOOL" --file "$DEFCONFIG" --enable OVERLAY_FS
"$CFG_TOOL" --file "$DEFCONFIG" --enable TMPFS
"$CFG_TOOL" --file "$DEFCONFIG" --enable TMPFS_XATTR
"$CFG_TOOL" --file "$DEFCONFIG" --enable TMPFS_POSIX_ACL

# SukiSU-Nova built-in
"$CFG_TOOL" --file "$DEFCONFIG" --enable KSU
"$CFG_TOOL" --file "$DEFCONFIG" --enable KSU_FEATURE_ADBROOT
"$CFG_TOOL" --file "$DEFCONFIG" --disable KSU_DEBUG

# KPM (Kernel Patch Modules)
if [ "$ENABLE_KPM" = "true" ]; then
  "$CFG_TOOL" --file "$DEFCONFIG" --enable KPM
  "$CFG_TOOL" --file "$DEFCONFIG" --enable KALLSYMS
  "$CFG_TOOL" --file "$DEFCONFIG" --enable KALLSYMS_ALL
else
  "$CFG_TOOL" --file "$DEFCONFIG" --disable KPM
fi

# SUSFS (v2.4.0)
if [ "$ENABLE_SUSFS" = "true" ]; then
  "$CFG_TOOL" --file "$DEFCONFIG" --enable KSU_SUSFS
  if grep -q 'config KSU_SUSFS_INLINE_HOOK' "$KERNEL_DIR/drivers/kernelsu/Kconfig"; then
    "$CFG_TOOL" --file "$DEFCONFIG" --enable KSU_SUSFS_INLINE_HOOK
  fi
  "$CFG_TOOL" --file "$DEFCONFIG" --enable KSU_SUSFS_SUS_PATH
  "$CFG_TOOL" --file "$DEFCONFIG" --enable KSU_SUSFS_SUS_MOUNT
  "$CFG_TOOL" --file "$DEFCONFIG" --enable KSU_SUSFS_SUS_KSTAT
  "$CFG_TOOL" --file "$DEFCONFIG" --enable KSU_SUSFS_SPOOF_UNAME
  "$CFG_TOOL" --file "$DEFCONFIG" --enable KSU_SUSFS_ENABLE_LOG
  "$CFG_TOOL" --file "$DEFCONFIG" --enable KSU_SUSFS_HIDE_KSU_SUSFS_SYMBOLS
  "$CFG_TOOL" --file "$DEFCONFIG" --enable KSU_SUSFS_SPOOF_CMDLINE_OR_BOOTCONFIG
  "$CFG_TOOL" --file "$DEFCONFIG" --enable KSU_SUSFS_OPEN_REDIRECT
  "$CFG_TOOL" --file "$DEFCONFIG" --enable KSU_SUSFS_SUS_MAP
  "$CFG_TOOL" --file "$DEFCONFIG" --enable KSU_SUSFS_PRIORITY_UID_FILTER
else
  "$CFG_TOOL" --file "$DEFCONFIG" --disable KSU_SUSFS
fi

# Baseband-guard LSM (append to standard GKI LSM list)
if [ "$ENABLE_BBG" = "true" ]; then
  "$CFG_TOOL" --file "$DEFCONFIG" --enable BBG
  "$CFG_TOOL" --file "$DEFCONFIG" --set-str LSM \
    "landlock,lockdown,yama,loadpin,safesetid,integrity,selinux,smack,tomoyo,apparmor,bpf,baseband_guard"
fi

# Re-Kernel
if [ "$ENABLE_REKERNEL" = "true" ]; then
  "$CFG_TOOL" --file "$DEFCONFIG" --enable REKERNEL
  "$CFG_TOOL" --file "$DEFCONFIG" --disable REKERNEL_NETWORK
fi

# TCP BBR + FQ default qdisc (preserves KMI; intentionally does NOT enable NF_TABLES)
if [ "$ENABLE_BBR" = "true" ]; then
  "$CFG_TOOL" --file "$DEFCONFIG" --enable TCP_CONG_ADVANCED
  "$CFG_TOOL" --file "$DEFCONFIG" --enable TCP_CONG_BBR
  "$CFG_TOOL" --file "$DEFCONFIG" --enable DEFAULT_BBR
  "$CFG_TOOL" --file "$DEFCONFIG" --set-str DEFAULT_TCP_CONG "bbr"
  "$CFG_TOOL" --file "$DEFCONFIG" --enable NET_SCH_FQ
  "$CFG_TOOL" --file "$DEFCONFIG" --enable NET_SCH_DEFAULT
  "$CFG_TOOL" --file "$DEFCONFIG" --enable DEFAULT_FQ
  "$CFG_TOOL" --file "$DEFCONFIG" --set-str DEFAULT_NET_SCH "fq"
fi

# LTO mode
case "$LTO_MODE" in
  thin)
    "$CFG_TOOL" --file "$DEFCONFIG" --disable LTO_NONE
    "$CFG_TOOL" --file "$DEFCONFIG" --disable LTO_CLANG_FULL
    "$CFG_TOOL" --file "$DEFCONFIG" --enable LTO_CLANG_THIN
    ;;
  none)
    "$CFG_TOOL" --file "$DEFCONFIG" --disable LTO_CLANG_THIN
    "$CFG_TOOL" --file "$DEFCONFIG" --disable LTO_CLANG_FULL
    "$CFG_TOOL" --file "$DEFCONFIG" --enable LTO_NONE
    ;;
  *)
    echo "Unknown LTO_MODE: $LTO_MODE" >&2
    exit 1
    ;;
esac

# Generate resolved .config
log "Generating resolved .config via gki_defconfig"
mkdir -p "$OUT_DIR"
make \
  O="$OUT_DIR" \
  ARCH=arm64 \
  LLVM=1 \
  LLVM_IAS=1 \
  CROSS_COMPILE=aarch64-linux-gnu- \
  gki_defconfig

log "Effective configuration check"
grep -E '^(CONFIG_LOCALVERSION|CONFIG_KSU|CONFIG_KPM|CONFIG_BBG|CONFIG_LSM=|CONFIG_REKERNEL|CONFIG_TCP_CONG_BBR|CONFIG_DEFAULT_TCP_CONG|CONFIG_NET_SCH_FQ|CONFIG_NET_SCH_DEFAULT|CONFIG_DEFAULT_FQ|CONFIG_DEFAULT_NET_SCH|CONFIG_ZRAM=|CONFIG_CRYPTO_LZ4=|CONFIG_CRYPTO_ZSTD=|CONFIG_NETFILTER_XT_TARGET_TPROXY=|CONFIG_NF_TABLES|CONFIG_MODVERSIONS=|CONFIG_MODULE_SIG|CONFIG_LTO|CONFIG_CFI_CLANG)' \
  "$OUT_DIR/.config" | sort

# Guardrail: verify we did not accidentally enable NF_TABLES or alter CONFIG_ZRAM=m
if grep -q '^CONFIG_NF_TABLES=y' "$OUT_DIR/.config"; then
  echo "[ERROR] CONFIG_NF_TABLES=y detected! Refusing to break android14-6.1 KMI." >&2
  exit 1
fi
if ! grep -q '^CONFIG_ZRAM=m' "$OUT_DIR/.config"; then
  echo "[ERROR] CONFIG_ZRAM is no longer =m! Check defconfig for KMI safety." >&2
  exit 1
fi

KREL="$(make -s O="$OUT_DIR" ARCH=arm64 LLVM=1 LLVM_IAS=1 LOCALVERSION="" kernelrelease)"
if [ "${#KREL}" -gt 64 ]; then
  echo "[ERROR] kernelrelease exceeds 64-byte UTS limit: $KREL (${#KREL} chars)" >&2
  exit 1
fi
printf '%s\n' "$KREL" > "$WORK_DIR/kernel_release.txt"
echo "Resolved kernelrelease: $KREL"
