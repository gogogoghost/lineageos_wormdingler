#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
set -euo pipefail

if [[ $# != 4 ]]; then
    printf 'Usage: %s ANDROID_ROOT TARGET_FILES_ZIP OUTPUT_DIRECTORY RELEASE_KEY_DIRECTORY\n' "$0" >&2
    exit 2
fi
port=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
android=$(realpath -e -- "$1")
unsigned=$(realpath -e -- "$2")
output=$(realpath -m -- "$3")
keys=$(realpath -m -- "$4")
case "$keys/" in
    "$port/"*|"$android/"*) printf 'Store release keys outside both source trees.\n' >&2; exit 1 ;;
esac
mkdir -p -- "$output"
name=lineage-24.0-wormdingler-usb-user-signed
artifacts=("$name.img" "$name.img.sha256" "$name.zip" "$name.zip.sha256" "$name.zip.sig" release-public.pem)
for artifact in "${artifacts[@]}"; do
    if [[ -e "$output/$artifact" || -L "$output/$artifact" ]]; then
        printf 'Output already exists: %s\n' "$output/$artifact" >&2
        exit 1
    fi
done

export ANDROID_BUILD_TOP="$android"
export ANDROID_HOST_OUT="${ANDROID_HOST_OUT:-$android/out/host/linux-x86}"
export ANDROID_PRODUCT_OUT="${ANDROID_PRODUCT_OUT:-$android/out/target/product/wormdingler}"
host="$ANDROID_HOST_OUT/bin"
board="$android/device/google/wormdingler"
apk="$android/vendor/google/wormdingler/magisk/Magisk-v31.1.apk"
while IFS= read -r -d '' file; do
    cmp -- "$port/$file" "$android/$file" || {
        printf 'Android source tree is stale for %s; run scripts/prepare.sh --sync-board-files.\n' "$file" >&2
        exit 1
    }
done < <(git -C "$port" ls-files -z --cached --others --exclude-standard -- \
    device/google/wormdingler vendor/google/wormdingler)
export PATH="$host:$android/prebuilts/jdk/jdk21/linux-x86/bin:$PATH"
export WORMDINGLER_SERIAL_SHELL=0 WORMDINGLER_CRASH_SERIAL=0
export WORMDINGLER_CONSOLE_LOGLEVEL=4 WORMDINGLER_SERIAL_CONSOLE=1
if [[ -d "$keys/vboot" ]]; then
    export WORMDINGLER_BOOT_KEYS="${WORMDINGLER_BOOT_KEYS:-$keys/vboot}"
fi
cd -- "$android"
for tool in sign_target_files_apks build_super_image avbtool unpack_bootimg lpdump lpunpack \
            fsck.erofs deapexer debugfs_static wormdingler-erofs-label checkpolicy sepolicy-analyze \
            simg2img mke2fs futility cgpt lz4 cpio unzip zip openssl; do
    command -v "$tool" >/dev/null || { printf 'Missing host tool: %s\n' "$tool" >&2; exit 1; }
done
test -s "$ANDROID_PRODUCT_OUT/userdata.img"
test -s "$apk"
test -s "$port/patches/series.tsv"
python3 - "$apk" "$port/vendor/dependencies.json" <<'PY'
import hashlib, json, pathlib, sys
apk, manifest = pathlib.Path(sys.argv[1]), json.loads(pathlib.Path(sys.argv[2]).read_text())
expected = manifest["magisk"]["sha256"]
actual = hashlib.sha256(apk.read_bytes()).hexdigest()
if actual != expected:
    raise SystemExit(f"Magisk APK SHA-256 mismatch: {actual} != {expected}")
PY
host_arch=$(uname -m)
case "$host_arch" in
    x86_64) magiskboot_arch=x86_64 ;;
    aarch64|arm64) magiskboot_arch=arm64-v8a ;;
    *) printf 'Unsupported host architecture for magiskboot: %s\n' "$host_arch" >&2; exit 1 ;;
esac
python3 "$port/scripts/validate-target-files.py" "$unsigned" --product-out "$ANDROID_PRODUCT_OUT"
stage=$(mktemp -d -- "$output/.wormdingler-release.XXXXXX")
trap 'rm -rf -- "$stage"' EXIT
export TMPDIR="$stage/tmp"
mkdir -p -- "$TMPDIR" "$stage/input" "$stage/magisk"
image="$stage/$name.img"
package="$stage/$name.zip"
WORMDINGLER_UBOOT_ENV_FILE="$stage/u-boot.env" "$board/build-u-boot.sh" > "$stage/u-boot-build.log"
source "$stage/u-boot.env"
export WORMDINGLER_UBOOT_BINARY WORMDINGLER_UBOOT_DTB

signed="$stage/signed-target-files.zip"
python3 "$port/scripts/sign-target-files.py" "$host" "$keys" "$unsigned" "$signed"
build_super_image "$signed" "$stage/input/super.img"
ln -s -- "$ANDROID_PRODUCT_OUT/userdata.img" "$stage/input/userdata.img"
unzip -p "$signed" IMAGES/boot.img > "$stage/magisk/stock.img"
for file in boot_patch.sh util_functions.sh; do
    unzip -p "$apk" "assets/$file" > "$stage/magisk/$file"
done
for file in magisk magiskinit init-ld; do
    unzip -p "$apk" "lib/arm64-v8a/lib$file.so" > "$stage/magisk/$file"
done
unzip -p "$apk" "lib/$magiskboot_arch/libmagiskboot.so" > "$stage/magisk/magiskboot"
chmod 0755 "$stage/magisk/magiskboot"
(
    cd -- "$stage/magisk"
    BOOTMODE=false OUTFD=1 KEEPVERITY=true KEEPFORCEENCRYPT=true PATCHVBMETAFLAG=false \
        LEGACYSAR=false bash ./boot_patch.sh "$stage/magisk/stock.img"
    ./magiskboot cpio ramdisk.cpio \
        "add 0644 overlay.d/wormdingler-magisk-manager.rc $board/magisk-manager.rc" \
        "add 0755 overlay.d/sbin/install-magisk-manager.sh $board/install-magisk-manager.sh"
    ./magiskboot repack "$stage/magisk/stock.img"
)
install -m 0644 -- "$stage/magisk/new-boot.img" "$stage/input/boot.img"
unpack_bootimg --boot_img "$stage/magisk/stock.img" --out "$stage/stock"
unpack_bootimg --boot_img "$stage/input/boot.img" --out "$stage/patched"
cmp -- "$stage/stock/kernel" "$stage/patched/kernel"
cmp -- "$stage/stock/dtb" "$stage/patched/dtb"

python3 "$board/pack-usb-image.py" "$stage/input" "$image"
(cd -- "$stage" && sha256sum -- "$name.img" > "$name.img.sha256")
python3 "$board/wormdingler-disk.py" pack "$image" "$package"
openssl dgst -sha256 -keyform DER -sign "$keys/releasekey.pk8" -out "$package.sig" "$package"
openssl x509 -in "$keys/releasekey.x509.pem" -pubkey -noout > "$stage/release-public.pem"
openssl dgst -sha256 -verify "$stage/release-public.pem" -signature "$package.sig" "$package"
for artifact in "${artifacts[@]}"; do
    ln -T -- "$stage/$artifact" "$output/$artifact"
done
