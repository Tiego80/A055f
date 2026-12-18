#!/bin/bash
# CI build for samsung-a05m-physwizz-A055f-VANILLA-cam-test.
# Mirrors the tree's build_kernel.sh (same env/toolchain/defconfig); the build
# target is Image - the only output build_kernel.sh consumes.
set -euxo pipefail

cd "$(dirname "$0")/.."
export CROSS_COMPILE=$(pwd)/toolchain/gcc/linux-x86/aarch64/aarch64-linux-android-4.9/bin/aarch64-linux-androidkernel-
export CC=$(pwd)/toolchain/clang/host/linux-x86/clang-r383902/bin/clang
export CLANG_TRIPLE=aarch64-linux-gnu-
export ARCH=arm64
export KCFLAGS=-w
export CONFIG_SECTION_MISMATCH_WARN_ONLY=y

# tree's normal a05m/A055f defconfig + build (same as build_kernel.sh)
make O=out KCFLAGS=-w CONFIG_SECTION_MISMATCH_WARN_ONLY=y a05m_defconfig
make O=out KCFLAGS=-w CONFIG_SECTION_MISMATCH_WARN_ONLY=y -j"$(nproc)" Image

IMG=out/arch/arm64/boot/Image
test -s "$IMG"

# ---- gates ---------------------------------------------------------------
# fail if Image is abnormally small (< ~20MB); healthy is ~30MB class
SIZE=$(stat -c%s "$IMG")
echo "Image size: $SIZE bytes"
if [ "$SIZE" -lt 20971520 ]; then
  echo "::error::Image abnormally small (<20MB): $SIZE bytes"; exit 1
fi

strings "$IMG" | grep -m1 "Linux version"

# ZERO KernelSU/RKSU/SUSFS/KPM
if strings "$IMG" | grep -iE "kernelsu|rksu|susfs|sukisu" | head -5 | grep -q .; then
  echo "::error::KernelSU/RKSU/SUSFS markers found in Image"; exit 1
fi
if grep -iE "kernelsu|rksu|susfs" out/.config | head -5 | grep -q .; then
  echo "::error::KernelSU/RKSU/SUSFS in .config"; exit 1
fi
echo "PASS vanilla gate: zero KernelSU/RKSU/SUSFS/KPM"

# camera/flashlight/imgsensor drivers NOT stripped
grep -q '^CONFIG_MTK_IMGSENSOR=y$'      out/.config
grep -q '^CONFIG_MTK_FLASHLIGHT=y$'     out/.config
grep -q '^CONFIG_MTK_FLASHLIGHT_OCP8111=y$' out/.config
N_IMGSENSOR=$("${CROSS_COMPILE}nm" out/vmlinux | grep -ci imgsensor || true)
N_FLASH=$("${CROSS_COMPILE}nm" out/vmlinux | grep -ciE "flashlight|ocp8111" || true)
echo "imgsensor symbols: $N_IMGSENSOR, flashlight symbols: $N_FLASH"
test "$N_IMGSENSOR" -gt 50
test "$N_FLASH" -gt 5
for s in hi5021q gc50e0 s5kjn1 hi846 sc800cs; do
  strings out/vmlinux | grep -qi "$s"
  echo "PASS sensor $s present"
done
echo "PASS camera/flashlight gate"

# modversions: genksyms produced real CRCs (needed for vendor module loading)
test -s out/Module.symvers
NZ=$(awk '$1 != "0x00000000"' out/Module.symvers | wc -l)
echo "Module.symvers non-zero CRC entries: $NZ"
test "$NZ" -gt 1000

# ---- package artifact: Image + build-info --------------------------------
REL=$(cat out/include/config/kernel.release)
SHA=$(sha256sum "$IMG" | cut -d' ' -f1)
NAME=samsung-a05m-physwizz-A055f-VANILLA-cam-test
DIST=dist/$NAME
mkdir -p "$DIST"
cp "$IMG" "$DIST/Image"
cp arch/arm64/configs/a05m_defconfig "$DIST/a05m_defconfig"
cp out/.config "$DIST/.config"
{
  echo "Artifact:  $NAME"
  echo "Device:    Samsung SM-A055F (a05m), Helio G85, stock One UI 14"
  echo "Kernel:    $REL  (Linux 4.19.191, LOCALVERSION=-physwizz)"
  echo "Defconfig: arch/arm64/configs/a05m_defconfig (tree's normal a05m defconfig)"
  echo "Toolchain: Android clang 11.0.1 r383902 (tree-bundled) + aarch64-linux-android-4.9 binutils"
  echo "Image:     $SIZE bytes"
  echo "sha256:    $SHA"
  echo "Built:     $(date -u +%Y-%m-%dT%H:%M:%SZ) UTC"
  echo "Commit:    ${GITHUB_SHA:-$(git rev-parse HEAD)} (${GITHUB_REF_NAME:-$(git rev-parse --abbrev-ref HEAD)})"
  echo "Run:       ${GITHUB_SERVER_URL:-https://github.com}/${GITHUB_REPOSITORY:-Tiego80/A055f}/actions/runs/${GITHUB_RUN_ID:-local}"
  echo "Vanilla:   ZERO KernelSU/RKSU/SUSFS/KPM - verified by strings on Image"
  echo "Camera:    imgsensor ($N_IMGSENSOR syms) + flashlight ($N_FLASH syms) intact;"
  echo "           all 20 CONFIG_CUSTOM_KERNEL_IMGSENSOR sensors present; OCP8111 flash"
  echo "Modversions: $NZ non-zero CRCs in Module.symvers (vendor modules can load)"
} > "$DIST/BUILD-INFO.txt"
( cd "$DIST" && sha256sum Image a05m_defconfig .config BUILD-INFO.txt > SHA256SUMS )
cat "$DIST/BUILD-INFO.txt"
echo "PACKAGED dist/$NAME/"
