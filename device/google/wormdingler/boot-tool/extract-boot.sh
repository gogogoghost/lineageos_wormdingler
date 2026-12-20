#!/system/bin/sh
# SPDX-License-Identifier: Apache-2.0
set -eu

boot=${1:-/dev/block/by-name/android_boot}
output=${2:-/data/local/tmp/wormdingler-boot}
tool=/system/bin/wormdingler-boot-tool

if [ "$(id -u)" != 0 ]; then
    echo "Run this command from an adb shell with Magisk root." >&2
    exit 1
fi
if [ ! -x "$tool" ]; then
    echo "Missing $tool. Install a build containing the Wormdingler boot tools." >&2
    exit 1
fi
if [ ! -r "$boot" ]; then
    echo "Cannot read $boot" >&2
    exit 1
fi

mkdir -p "$output"
"$tool" extract "$boot" "$output"
sha256sum "$output/boot.img" > "$output/boot.img.sha256"
echo
echo "1. Copy $output/boot.img to a computer."
echo "2. Select that file in Magisk App and use Install > Select and Patch a File."
echo "3. Copy the patched image back to the device. Do not flash it as KERN-A."
echo "4. Run wormdingler-merge-boot PATCHED_BOOT [OUTPUT_BOOT] [SOURCE_BOOT]."
