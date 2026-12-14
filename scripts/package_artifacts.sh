#!/usr/bin/env bash
set -euo pipefail

: "${WORK_DIR:?WORK_DIR is required}"
: "${KERNEL_DIR:?KERNEL_DIR is required}"
: "${OUT_DIR:?OUT_DIR is required}"
: "${DIST_DIR:?DIST_DIR is required}"

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENABLE_KPM="${ENABLE_KPM:-true}"
ENABLE_SUSFS="${ENABLE_SUSFS:-true}"
ENABLE_BBG="${ENABLE_BBG:-true}"
ENABLE_REKERNEL="${ENABLE_REKERNEL:-true}"
ENABLE_BBR="${ENABLE_BBR:-true}"
LTO_MODE="${LTO_MODE:-none}"

log() { printf '\n==> %s\n' "$*"; }
die() { printf '[ERROR] %s\n' "$*" >&2; exit 1; }

IMAGE_PATH="$OUT_DIR/arch/arm64/boot/Image"
[ -f "$IMAGE_PATH" ] || die "Kernel Image not found at $IMAGE_PATH"

KREL="$(cat "$WORK_DIR/kernel_release.txt")"
KREL_SHORT="$(printf '%s' "$KREL" | sed -E 's/-g[0-9a-f]{7,}$//')"
SUKISU_VER="$(cat "$WORK_DIR/sukisu_version.txt")"
SUSFS_VER="$(cat "$WORK_DIR/susfs_version.txt")"
BBG_VER="$(cat "$WORK_DIR/bbg_version.txt")"
REKERNEL_VER="$(cat "$WORK_DIR/rekernel_version.txt")"
BUILD_DATE="$(date -u +%Y%m%d-%H%M)"
RELEASE_TAG="shiba-${KREL_SHORT}-${BUILD_DATE}"

# ------------------------------------------------------------------------------
# 1. Fetch SukiSU_patch (provides AnyKernel3 template and fallback patch_linux)
# ------------------------------------------------------------------------------
log "Fetching SukiSU_patch assets"
SUKISU_PATCH_DIR="$WORK_DIR/SukiSU_patch"
rm -rf "$SUKISU_PATCH_DIR"
git clone --depth=1 https://github.com/SukiSU-Nova/SukiSU_patch.git "$SUKISU_PATCH_DIR"

# ------------------------------------------------------------------------------
# 2. Prepare AOSP mkbootimg + avbtool + ephemeral RSA2048 AVB signing key
#    Matches Pixel 8 stock boot.img: Header v4, 4096 page size, 64 MiB AVB footer
# ------------------------------------------------------------------------------
log "Preparing AOSP mkbootimg and avbtool"
MKBOOTIMG_DIR="$WORK_DIR/mkbootimg"
AVB_DIR="$WORK_DIR/avb"
rm -rf "$MKBOOTIMG_DIR" "$AVB_DIR"
git clone --depth=1 https://android.googlesource.com/platform/system/tools/mkbootimg "$MKBOOTIMG_DIR"
git clone --depth=1 https://android.googlesource.com/platform/external/avb "$AVB_DIR"

# Load Pixel 8 AVB metadata (os_version, security_patch, fingerprint)
AVB_OS_VERSION="${AVB_OS_VERSION:-17}"
AVB_SECURITY_PATCH="${AVB_SECURITY_PATCH:-2026-12-05}"
AVB_FINGERPRINT="${AVB_FINGERPRINT:-google/shiba/shiba:17/CP4A.261205.008.B2/16937301:user/release-keys}"
if [ -f "$REPO_ROOT/config/avb.env" ]; then
  # shellcheck disable=SC1091
  . "$REPO_ROOT/config/avb.env"
fi
AVB_ROLLBACK_INDEX="$(date -u -d "$AVB_SECURITY_PATCH" +%s)"

AVB_KEY="$WORK_DIR/avb_boot_rsa4096.pem"
openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:4096 -out "$AVB_KEY"

build_shiba_boot_img() {
  local raw_image=$1
  local out_lz4=$2
  local out_boot=$3

  lz4 -f -l -12 --favor-decSpeed "$raw_image" "$out_lz4"
  local magic
  magic="$(od -An -tx1 -N4 "$out_lz4" | tr -d ' \n')"
  [ "$magic" = "02214c18" ] || die "Unexpected LZ4-legacy magic: $magic (expected 02214c18)"

  python3 "$MKBOOTIMG_DIR/mkbootimg.py" \
    --kernel "$out_lz4" \
    --header_version 4 \
    --pagesize 4096 \
    -o "$out_boot"

  python3 "$AVB_DIR/avbtool.py" add_hash_footer \
    --partition_name boot \
    --partition_size $((64 * 1024 * 1024)) \
    --image "$out_boot" \
    --algorithm SHA256_RSA4096 \
    --key "$AVB_KEY" \
    --rollback_index "$AVB_ROLLBACK_INDEX" \
    --prop "com.android.build.boot.os_version:${AVB_OS_VERSION}" \
    --prop "com.android.build.boot.fingerprint:${AVB_FINGERPRINT}" \
    --prop "com.android.build.boot.security_patch:${AVB_SECURITY_PATCH}"

  ls -lh "$out_lz4" "$out_boot"
}

# Preserve a clean pre-KPM boot image for A/B boot verification on kCFI devices
NOKPM_BOOT_IMG=""
if [ "$ENABLE_KPM" = "true" ]; then
  log "Building pre-KPM fallback boot image (for kCFI A/B diagnostics)"
  NOKPM_BOOT_IMG="$DIST_DIR/boot-shiba-${KREL_SHORT}-nokpm.img"
  build_shiba_boot_img "$IMAGE_PATH" "$WORK_DIR/Image.nokpm.lz4" "$NOKPM_BOOT_IMG"
fi

# ------------------------------------------------------------------------------
# 3. Apply KPM (patch_linux) to uncompressed Image BEFORE lz4 compression
# ------------------------------------------------------------------------------
if [ "$ENABLE_KPM" = "true" ]; then
  log "Applying KPM (patch_linux) to uncompressed Image"
  KPM_DIR="$WORK_DIR/kpm"
  mkdir -p "$KPM_DIR"

  # Prefer latest release asset from SukiSU_KernelPatch_patch, fall back to SukiSU_patch
  PATCH_LINUX="$KPM_DIR/patch_linux"
  if curl -fLsS "https://github.com/SukiSU-Nova/SukiSU_KernelPatch_patch/releases/latest/download/patch_linux" -o "$PATCH_LINUX"; then
    echo "Downloaded latest patch_linux from SukiSU_KernelPatch_patch releases."
  else
    cp -f "$SUKISU_PATCH_DIR/kpm/patch_linux" "$PATCH_LINUX"
    echo "Using fallback patch_linux from SukiSU_patch."
  fi
  chmod +x "$PATCH_LINUX"

  cp -f "$IMAGE_PATH" "$KPM_DIR/Image"
  (
    cd "$KPM_DIR"
    "$PATCH_LINUX"
  )
  [ -f "$KPM_DIR/oImage" ] || die "patch_linux did not produce oImage"
  mv -f "$KPM_DIR/oImage" "$IMAGE_PATH"
  echo "KPM successfully patched into Image."
fi

# ------------------------------------------------------------------------------
# 4. Compress final Image to LZ4-legacy & build 64 MiB AVB-signed boot.img
# ------------------------------------------------------------------------------
log "Compressing final Image to LZ4-legacy and building 64 MiB boot.img"
cp -f "$IMAGE_PATH" "$DIST_DIR/Image"
BOOT_IMG="$DIST_DIR/boot-shiba-${KREL_SHORT}.img"
build_shiba_boot_img "$DIST_DIR/Image" "$DIST_DIR/Image.lz4" "$BOOT_IMG"

# ------------------------------------------------------------------------------
# 5. Package AnyKernel3 zip (for Kernel Flasher / Horizon Kernel Flasher)
# ------------------------------------------------------------------------------
log "Packaging AnyKernel3 zip"
AK3_DIR="$WORK_DIR/AnyKernel3"
rm -rf "$AK3_DIR"
cp -r "$SUKISU_PATCH_DIR/AnyKernel3" "$AK3_DIR"
cp -f "$DIST_DIR/Image.lz4" "$AK3_DIR/Image.lz4"

sed -i "s#^kernel\.string=.*#kernel.string=Pixel 8 (shiba) GKI ${KREL} - SukiSU Nova + SUSFS#" "$AK3_DIR/anykernel.sh"

AK3_ZIP="$DIST_DIR/AnyKernel3-shiba-${KREL_SHORT}.zip"
(
  cd "$AK3_DIR"
  zip -r9 "$AK3_ZIP" . -x ".git*" "README.md"
)
ls -lh "$AK3_ZIP"

# ------------------------------------------------------------------------------
# 6. Package companion ZRAM (lz4) + BBR SukiSU/KernelSU module
# ------------------------------------------------------------------------------
if [ -d "$REPO_ROOT/modules/shiba-zram-bbr" ]; then
  log "Packaging shiba-zram-bbr companion module"
  MOD_ZIP="$DIST_DIR/shiba-zram-bbr-module.zip"
  (
    cd "$REPO_ROOT/modules/shiba-zram-bbr"
    zip -r9 "$MOD_ZIP" .
  )
  ls -lh "$MOD_ZIP"
fi

# ------------------------------------------------------------------------------
# 7. Write build metadata, release notes, and SHA256SUMS
# ------------------------------------------------------------------------------
cat > "$DIST_DIR/build-info.txt" <<EOF
device=Pixel 8 (shiba)
kmi=android14-6.1 (KMI_GENERATION=$(cat "$WORK_DIR/kmi_gen.txt"))
kernel_branch=${KERNEL_BRANCH:-android14-6.1-2026-12}
kernel_release=${KREL}
sukisu_nova=${SUKISU_VER}
susfs=${SUSFS_VER}
kpm=${ENABLE_KPM}
baseband_guard=${BBG_VER}
rekernel=${REKERNEL_VER}
bbr=${ENABLE_BBR}
lto=${LTO_MODE}
build_identity=${KBUILD_BUILD_USER:-build-user}@${KBUILD_BUILD_HOST:-build-host}
build_utc=${BUILD_DATE}
EOF

cat > "$DIST_DIR/RELEASE_NOTES.md" <<EOF
## Pixel 8 (\`shiba\`) GKI Kernel Build

- **Kernel Release**: \`${KREL}\`
- **AOSP Branch**: \`${KERNEL_BRANCH:-android14-6.1-2026-12}\` (4 KB page size, KMI \`android14-11\`)
- **SukiSU Nova**: \`${SUKISU_VER}\` (KPM: \`${ENABLE_KPM}\`)
- **SUSFS**: \`${SUSFS_VER}\`
- **Baseband-guard**: \`${BBG_VER}\`
- **Re-Kernel**: \`${REKERNEL_VER}\`
- **TCP BBR + FQ**: \`${ENABLE_BBR}\`
- **LTO**: \`${LTO_MODE}\`

### Flashing

- **First-time via Fastboot**:
  \`\`\`bash
  fastboot flash boot $(basename "$BOOT_IMG")
  fastboot reboot
  \`\`\`
- **Update via Kernel Flasher / Horizon Kernel Flasher**:
  Flash \`$(basename "$AK3_ZIP")\`.
- **Optional ZRAM (LZ4) + BBR Module**:
  Install \`shiba-zram-bbr-module.zip\` inside SukiSU Nova Manager.
EOF

(
  cd "$DIST_DIR"
  SUM_FILES=("$(basename "$BOOT_IMG")" "$(basename "$AK3_ZIP")" Image Image.lz4)
  [ -n "$NOKPM_BOOT_IMG" ] && [ -f "$(basename "$NOKPM_BOOT_IMG")" ] && SUM_FILES+=("$(basename "$NOKPM_BOOT_IMG")")
  [ -f shiba-zram-bbr-module.zip ] && SUM_FILES+=(shiba-zram-bbr-module.zip)
  sha256sum "${SUM_FILES[@]}" > SHA256SUMS.txt
)

if [ -n "${GITHUB_OUTPUT:-}" ]; then
  {
    echo "release_tag=${RELEASE_TAG}"
    echo "kernel_release=${KREL}"
  } >> "$GITHUB_OUTPUT"
fi

log "Packaging complete. Tag: ${RELEASE_TAG}"
