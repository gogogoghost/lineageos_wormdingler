#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
set -euo pipefail

if [[ $# != 3 ]]; then
    printf 'Usage: %s ANDROID_ROOT OUTPUT_DIRECTORY RELEASE_KEY_DIRECTORY\n' "$0" >&2
    exit 2
fi
port=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
android=$(realpath -e -- "$1")
output=$(realpath -m -- "$2")
keys=$(realpath -m -- "$3")
case "$keys/" in
    "$port/"*|"$android/"*) printf 'Store release keys outside both source trees.\n' >&2; exit 1 ;;
esac
name=lineage-24.0-wormdingler-usb-user-signed
for artifact in "$name.img" "$name.img.sha256" "$name.zip" "$name.zip.sha256" "$name.zip.sig" release-public.pem; do
    if [[ -e "$output/$artifact" || -L "$output/$artifact" ]]; then
        printf 'Output already exists: %s\n' "$output/$artifact" >&2
        exit 1
    fi
done
if [[ ! -r "$android/vendor/google/wormdingler/magisk/Magisk-v31.1.apk" ||
      ! -r "$android/kernel/google/wormdingler/drivers/mmc/host/cqhci-core.c" ]]; then
    printf 'Prepare the pinned Android source tree with scripts/prepare.sh first.\n' >&2
    exit 1
fi

cd -- "$android"
export GOGC="${GOGC:-15}" GOMEMLIMIT="${GOMEMLIMIT:-10GiB}"
export SOONG_INCREMENTAL_ANALYSIS="${SOONG_INCREMENTAL_ANALYSIS:-false}"
export NINJA_HIGHMEM_NUM_JOBS="${NINJA_HIGHMEM_NUM_JOBS:-2}"
set +u
source build/envsetup.sh
lunch lineage_wormdingler-cp2a-user
set -u
m -j"${LINEAGE_BUILD_JOBS:-8}" target-files-package userdataimage otatools fsck.erofs \
    wormdingler-erofs-label lpdump lpunpack checkpolicy sepolicy-analyze

exec "$port/scripts/package-release.sh" "$android" \
    "$ANDROID_PRODUCT_OUT/obj/PACKAGING/target_files_intermediates/lineage_wormdingler-target_files.zip" \
    "$output" "$keys"
