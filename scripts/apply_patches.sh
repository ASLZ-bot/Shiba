#!/usr/bin/env bash
set -euo pipefail

: "${WORK_DIR:?WORK_DIR is required}"
: "${KERNEL_DIR:?KERNEL_DIR is required}"
SUKISU_BRANCH="${SUKISU_BRANCH:-builtin-new}"
ENABLE_SUSFS="${ENABLE_SUSFS:-true}"
ENABLE_BBG="${ENABLE_BBG:-true}"
ENABLE_REKERNEL="${ENABLE_REKERNEL:-true}"

log()  { printf '\n==> %s\n' "$*"; }
warn() { printf '[WARN] %s\n' "$*" >&2; }
die()  { printf '[ERROR] %s\n' "$*" >&2; exit 1; }

cd "$KERNEL_DIR"

# Record upstream short SHA before applying any local patches
UPSTREAM_SHA="$(git rev-parse --short=12 HEAD)"
printf '%s\n' "$UPSTREAM_SHA" > "$WORK_DIR/upstream_sha.txt"

# Read KMI generation from build.config.common (e.g. KMI_GENERATION=11)
KMI_GEN="$(awk -F= '/^KMI_GENERATION=/{print $2; exit}' build.config.common 2>/dev/null || echo 11)"
printf '%s\n' "$KMI_GEN" > "$WORK_DIR/kmi_gen.txt"

# ------------------------------------------------------------------------------
# 1. SukiSU-Nova (source-integrated builtin/builtin-new with native SUSFS support)
# ------------------------------------------------------------------------------
log "Integrating SukiSU-Nova (branch: ${SUKISU_BRANCH})"
rm -rf "$KERNEL_DIR/KernelSU"
git clone --depth=1 --branch "$SUKISU_BRANCH" \
  https://github.com/SukiSU-Nova/SukiSU-Nova.git "$KERNEL_DIR/KernelSU"

SUKISU_SHA="$(git -C "$KERNEL_DIR/KernelSU" rev-parse --short=8 HEAD)"
printf '%s\n' "${SUKISU_BRANCH}@${SUKISU_SHA}" > "$WORK_DIR/sukisu_version.txt"

ln -sfn "../KernelSU/kernel" "$KERNEL_DIR/drivers/kernelsu"
[ -f "$KERNEL_DIR/drivers/kernelsu/Kconfig" ] || die "drivers/kernelsu symlink is broken"

if ! grep -q 'kernelsu' "$KERNEL_DIR/drivers/Makefile"; then
  printf '\nobj-$(CONFIG_KSU) += kernelsu/\n' >> "$KERNEL_DIR/drivers/Makefile"
fi

if ! grep -q 'drivers/kernelsu/Kconfig' "$KERNEL_DIR/drivers/Kconfig"; then
  sed -i '/endmenu/i\source "drivers/kernelsu/Kconfig"' "$KERNEL_DIR/drivers/Kconfig"
fi

# ------------------------------------------------------------------------------
# 2. SUSFS (gki-android14-6.1)
#    Note: SukiSU-Nova builtin / builtin-new already bundles KernelSU-side SUSFS
#    integration, so we only copy fs/include sources and apply the kernel patch.
# ------------------------------------------------------------------------------
if [ "$ENABLE_SUSFS" = "true" ]; then
  log "Integrating SUSFS (gki-android14-6.1)"
  SUSFS_DIR="$WORK_DIR/susfs4ksu"
  rm -rf "$SUSFS_DIR"
  git clone --depth=1 --branch gki-android14-6.1 \
    https://gitlab.com/simonpunk/susfs4ksu.git "$SUSFS_DIR"

  KP="$SUSFS_DIR/kernel_patches"
  cp -fv "$KP/fs/"*.c "$KERNEL_DIR/fs/"
  cp -fv "$KP/include/linux/"*.h "$KERNEL_DIR/include/linux/"

  SUSFS_VER="$(sed -n 's/^#define SUSFS_VERSION[[:space:]]*"\([^"]*\)".*/\1/p' "$KERNEL_DIR/include/linux/susfs.h" | head -n1)"
  printf '%s\n' "${SUSFS_VER:-unknown}" > "$WORK_DIR/susfs_version.txt"
  echo "Detected SUSFS version: ${SUSFS_VER:-unknown}"

  SUSFS_PATCH="$KP/50_add_susfs_in_gki-android14-6.1.patch"
  [ -f "$SUSFS_PATCH" ] || die "Missing $SUSFS_PATCH"

  if patch -p1 --forward --batch --fuzz=3 < "$SUSFS_PATCH"; then
    echo "SUSFS kernel patch applied cleanly."
  else
    die "SUSFS kernel patch failed to apply cleanly on $KERNEL_BRANCH."
  fi
else
  printf 'disabled\n' > "$WORK_DIR/susfs_version.txt"
fi

# ------------------------------------------------------------------------------
# 3. Baseband-guard LSM (vc-teahouse/Baseband-guard)
# ------------------------------------------------------------------------------
if [ "$ENABLE_BBG" = "true" ]; then
  log "Integrating Baseband-guard LSM"
  curl -fLsS "https://raw.githubusercontent.com/vc-teahouse/Baseband-guard/main/setup.sh" | bash
  BBG_SHA="$(git -C "$KERNEL_DIR/Baseband-guard" rev-parse --short=8 HEAD 2>/dev/null || echo unknown)"
  printf '%s\n' "$BBG_SHA" > "$WORK_DIR/bbg_version.txt"
else
  printf 'disabled\n' > "$WORK_DIR/bbg_version.txt"
fi

# ------------------------------------------------------------------------------
# 4. Re-Kernel (Sakion-Team/Re-Kernel)
# ------------------------------------------------------------------------------
if [ "$ENABLE_REKERNEL" = "true" ]; then
  log "Integrating Re-Kernel"
  REKERNEL_DIR="$WORK_DIR/Re-Kernel"
  rm -rf "$REKERNEL_DIR"
  git clone --depth=1 https://github.com/Sakion-Team/Re-Kernel.git "$REKERNEL_DIR"

  REKERNEL_SHA="$(git -C "$REKERNEL_DIR" rev-parse --short=8 HEAD)"
  printf '%s\n' "$REKERNEL_SHA" > "$WORK_DIR/rekernel_version.txt"

  # patches.sh expects arch/arm64/configs/defconfig to exist; provide a temporary
  # dummy if missing (real options are set in gki_defconfig by configure_defconfig.sh).
  CREATED_DUMMY_DEFCONFIG=0
  if [ ! -f "$KERNEL_DIR/arch/arm64/configs/defconfig" ]; then
    touch "$KERNEL_DIR/arch/arm64/configs/defconfig"
    CREATED_DUMMY_DEFCONFIG=1
  fi

  bash "$REKERNEL_DIR/Integrate/patches.sh"

  if [ "$CREATED_DUMMY_DEFCONFIG" -eq 1 ]; then
    rm -f "$KERNEL_DIR/arch/arm64/configs/defconfig"
  fi

  # Ensure JOBCTL_TRAP_FREEZE header is included on Linux 6.1 cgroup v2 freezer
  if [ -f "$KERNEL_DIR/drivers/rekernel/rekernel.h" ] && \
     ! grep -q 'linux/sched/jobctl.h' "$KERNEL_DIR/drivers/rekernel/rekernel.h"; then
    sed -i '/#include <linux\/freezer.h>/a #include <linux/sched/jobctl.h>' \
      "$KERNEL_DIR/drivers/rekernel/rekernel.h"
  fi

  # Fix Clang -Werror,-Wformat / -Wformat-extra-args in upstream rekernel.c
  if [ -f "$KERNEL_DIR/drivers/rekernel/rekernel.c" ]; then
    sed -i \
      -e 's/static const char\* rpc_type\[\]/static const char* __maybe_unused rpc_type[]/' \
      -e 's/seq_printf(m, "%d\\n", netlink_unit);/seq_printf(m, "%lu\\n", netlink_unit);/' \
      -e 's/NETLINK UNIT: %d\\n", netlink_unit);/NETLINK UNIT: %lu\\n", netlink_unit);/' \
      -e 's/sprintf(buff, "%d", netlink_unit);/sprintf(buff, "%lu", netlink_unit);/' \
      -e 's/dst_pid, task_uid(dst)\.val, rpc_type\[type\], -1);/dst_pid, task_uid(dst).val);/' \
      "$KERNEL_DIR/drivers/rekernel/rekernel.c"
  fi
else
  printf 'disabled\n' > "$WORK_DIR/rekernel_version.txt"
fi

# ------------------------------------------------------------------------------
# 5. Clean version string (no -dirty / + suffix; match official GKI format)
# ------------------------------------------------------------------------------
log "Creating empty .scmversion to prevent -dirty/+ suffixes"
: > "$KERNEL_DIR/.scmversion"

log "All patches applied successfully."
