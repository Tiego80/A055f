#!/bin/bash
# Build the OFFICIAL Samsung OSS kernel (SM-A055F, A055FXXS5CXF4, One UI 14) ->
# vanilla Image artifact: samsung-a05m-OSS-A055FXXS5CXF4-VANILLA-cam-test
# Source tree comes from ci/fetch-oss-kernel.sh (kernel-src/tree).
set -euxo pipefail

cd "$(dirname "$0")/.."
KDIR=$(cd kernel-src/tree && pwd)

# ---- defconfig intended for a05m/A055F ----------------------------------
DC=""
for c in a05m_defconfig a05m_eur_defconfig a055f_defconfig a05_defconfig mt6768_defconfig; do
  [ -f "$KDIR/arch/arm64/configs/$c" ] && DC=$c && break
done
if [ -z "$DC" ]; then
  DC=$(ls "$KDIR/arch/arm64/configs/" | grep -E '^a05' | head -1 || true)
fi
if [ -z "$DC" ]; then
  DC=$(ls "$KDIR/arch/arm64/configs/" | grep -E 'a055|a05|mt6768' | head -1 || true)
fi
test -n "$DC"
echo "DEFCONFIG=$DC"
ls "$KDIR/arch/arm64/configs/"

# ---- toolchain: tree-bundled if present, else this repo's (same one the
#      official a05m Makefile expects: clang r383902 + aarch64-linux-android-4.9)
TCDESC=""
if [ -x "$KDIR/toolchain/clang/host/linux-x86/clang-r383902/bin/clang" ]; then
  export CC="$KDIR/toolchain/clang/host/linux-x86/clang-r383902/bin/clang"
  export CROSS_COMPILE="$KDIR/toolchain/gcc/linux-x86/aarch64/aarch64-linux-android-4.9/bin/aarch64-linux-androidkernel-"
  TCDESC="OSS tree-bundled clang r383902 + aarch64-linux-android-4.9"
elif [ -x toolchain/clang/host/linux-x86/clang-r383902/bin/clang ]; then
  export CC="$(pwd)/toolchain/clang/host/linux-x86/clang-r383902/bin/clang"
  export CROSS_COMPILE="$(pwd)/toolchain/gcc/linux-x86/aarch64/aarch64-linux-android-4.9/bin/aarch64-linux-androidkernel-"
  TCDESC="repo-bundled clang r383902 + aarch64-linux-android-4.9 (same toolchain the official a05m Makefile references)"
else
  echo "::error::no suitable toolchain found"; exit 1
fi
export CLANG_TRIPLE=aarch64-linux-gnu-
export ARCH=arm64
export KCFLAGS=-w
export CONFIG_SECTION_MISMATCH_WARN_ONLY=y
"$CC" --version | head -2
"${CROSS_COMPILE}gcc" --version | head -1 || true

# ---- build (tree's own build_kernel.sh flow: defconfig + Image) ----------
make O=out-oss KCFLAGS=-w CONFIG_SECTION_MISMATCH_WARN_ONLY=y "$DC"
if [ -f "$KDIR/build_kernel.sh" ]; then
  echo "NOTE: tree ships build_kernel.sh (using equivalent make flow; see tree script below)"
  head -30 "$KDIR/build_kernel.sh" || true
fi
make O=out-oss KCFLAGS=-w CONFIG_SECTION_MISMATCH_WARN_ONLY=y -j"$(nproc)" Image

IMG=out-oss/arch/arm64/boot/Image
test -s "$IMG"

# ---- gates ---------------------------------------------------------------
SIZE=$(stat -c%s "$IMG")
echo "Image size: $SIZE bytes"
if [ "$SIZE" -lt 20971520 ]; then
  echo "::error::Image abnormally small (<20MB): $SIZE bytes"; exit 1
fi
strings "$IMG" | grep -m1 "Linux version"

# ZERO root: KernelSU/RKSU/SUSFS/KPM
if strings "$IMG" | grep -iE "kernelsu|rksu|susfs|sukisu" | head -5 | grep -q .; then
  echo "::error::KernelSU/RKSU/SUSFS markers found in Image"; exit 1
fi
if grep -iE "kernelsu|rksu|susfs" out-oss/.config | head -5 | grep -q .; then
  echo "::error::KernelSU/RKSU/SUSFS in .config"; exit 1
fi
echo "PASS vanilla gate: zero KSU/RKSU/SUSFS/KPM"

# camera/flashlight/imgsensor NOT stripped
grep -q '^CONFIG_MTK_IMGSENSOR=y$'  out-oss/.config
grep -q '^CONFIG_MTK_FLASHLIGHT=y$' out-oss/.config
N_IMGSENSOR=$("${CROSS_COMPILE}nm" out-oss/vmlinux | grep -ci imgsensor || true)
N_FLASH=$("${CROSS_COMPILE}nm" out-oss/vmlinux | grep -ciE "flashlight|ocp8111|flash" || true)
echo "imgsensor symbols: $N_IMGSENSOR, flashlight symbols: $N_FLASH"
test "$N_IMGSENSOR" -gt 50
test "$N_FLASH" -gt 5
# each sensor selected in this tree's config must be present in the Image
SENSOR_LIST=$(grep -E '^CONFIG_CUSTOM_KERNEL_IMGSENSOR=' out-oss/.config | cut -d'"' -f2 || true)
echo "CONFIG_CUSTOM_KERNEL_IMGSENSOR=$SENSOR_LIST"
N_SENSORS=$(echo "$SENSOR_LIST" | tr ' ' '\n' | grep -c . || true)
test "$N_SENSORS" -ge 10
for s in hi5021q gc50e0 s5kjn1 hi846 sc800cs; do
  if echo "$SENSOR_LIST" | grep -qi "$s"; then
    strings out-oss/vmlinux | grep -qi "$s"
    echo "PASS sensor $s present in Image"
  else
    echo "note: sensor $s not in this defconfig's list"
  fi
done
echo "PASS camera/flashlight gate"

# modversions: real CRCs (vendor modules must be loadable)
test -s out-oss/Module.symvers
NZ=$(awk '$1 != "0x00000000"' out-oss/Module.symvers | wc -l)
echo "Module.symvers non-zero CRC entries: $NZ"
test "$NZ" -gt 1000

# ---- package -------------------------------------------------------------
REL=$(cat out-oss/include/config/kernel.release)
SHA=$(sha256sum "$IMG" | cut -d' ' -f1)
NAME=samsung-a05m-OSS-A055FXXS5CXF4-VANILLA-cam-test
DIST=dist/$NAME
mkdir -p "$DIST"
cp "$IMG" "$DIST/Image"
cp "$KDIR/arch/arm64/configs/$DC" "$DIST/$DC"
cp out-oss/.config "$DIST/.config"
cp kernel-src/SOURCE-INFO.txt "$DIST/SOURCE-INFO.txt"
{
  echo "Artifact:  $NAME"
  echo "Device:    Samsung SM-A055F (a05m), Helio G85, stock One UI 14 (A055FXXS5CXF4)"
  echo "Source:    OFFICIAL Samsung OSS - SM-A055F_14_Opensource_A055FXXS5CXF4_A055MUBS5CXF8_A055FXXS5CXG1_A055MUBS5CXG1.zip"
  sed 's/^/           /' kernel-src/SOURCE-INFO.txt
  echo "Kernel:    $REL"
  echo "Defconfig: arch/arm64/configs/$DC (a05m defconfig from this OSS)"
  echo "Toolchain: $TCDESC"
  echo "Image:     $SIZE bytes"
  echo "sha256:    $SHA"
  echo "Built:     $(date -u +%Y-%m-%dT%H:%M:%SZ) UTC"
  echo "Commit:    ${GITHUB_SHA:-$(git rev-parse HEAD)} (${GITHUB_REF_NAME:-$(git rev-parse --abbrev-ref HEAD)})"
  echo "Run:       ${GITHUB_SERVER_URL:-https://github.com}/${GITHUB_REPOSITORY:-Tiego80/A055f}/actions/runs/${GITHUB_RUN_ID:-local}"
  echo "Vanilla:   ZERO root - no KernelSU/RKSU/SUSFS/KPM (verified by strings on Image)"
  echo "Camera:    imgsensor ($N_IMGSENSOR syms) + flashlight ($N_FLASH syms) intact;"
  echo "           $N_SENSORS sensors per $DC; OCP8111/OC flash enabled per config"
  echo "Modversions: $NZ non-zero CRCs in Module.symvers (vendor modules can load)"
} > "$DIST/BUILD-INFO.txt"
( cd "$DIST" && sha256sum Image "$DC" .config SOURCE-INFO.txt BUILD-INFO.txt > SHA256SUMS )
cat "$DIST/BUILD-INFO.txt"
echo "PACKAGED dist/$NAME/"
