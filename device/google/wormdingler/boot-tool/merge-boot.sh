#!/system/bin/sh
# SPDX-License-Identifier: Apache-2.0
set -eu

patched=${1:-}
output=${2:-/data/local/tmp/wormdingler-android_boot-magisk.img}
source=${3:-/dev/block/by-name/android_boot}
tool=/system/bin/wormdingler-boot-tool
apk=${WORMDINGLER_MAGISK_APK:-}

usage() {
    echo "Usage: wormdingler-merge-boot PATCHED_BOOT [OUTPUT_BOOT] [SOURCE_BOOT]" >&2
    exit 2
}

[ -n "$patched" ] || usage
if [ "$(id -u)" != 0 ]; then
    echo "Run this command from an adb shell with Magisk root." >&2
    exit 1
fi
if [ ! -r "$patched" ] || [ ! -r "$source" ]; then
    echo "The patched boot image or source KERN-A cannot be read." >&2
    exit 1
fi
if [ ! -x "$tool" ]; then
    echo "Missing $tool. Install a build containing the Wormdingler boot tools." >&2
    exit 1
fi

umask 077
work=$(mktemp -d /data/local/tmp/wormdingler-merge.XXXXXX)
trap 'rm -rf -- "$work"' EXIT

source_magic=$(dd if="$source" bs=8 count=1 2>/dev/null || true)
if [ "$source_magic" = ANDROID! ]; then
    mkdir -p "$(dirname "$output")"
    "$tool" merge "$source" "$patched" "$output"
    "$tool" extract "$output" "$work/verify" >/dev/null
    test -s "$work/verify/boot.img"
    sha256sum "$output" > "$output.sha256"
    echo
    echo "Created Android second-stage boot image: $output"
    echo "SHA-256: $(cat "$output.sha256")"
    echo
    echo "Review the output before flashing. The script did not write any block device."
    echo "To flash it after review:"
    echo "  dd if=$output of=$source bs=4M conv=fsync"
    echo "  sync"
    exit 0
fi

if [ -z "$apk" ]; then
    apk=$(cmd package path --user 0 com.topjohnwu.magisk 2>/dev/null | sed -n 's/^package://p' | head -n 1)
fi
if [ -z "$apk" ] || [ ! -r "$apk" ]; then
    apk=/product/etc/wormdingler/magisk-manager.payload
fi
if [ ! -r "$apk" ]; then
    echo "Cannot find the installed Magisk APK or the bundled Magisk payload." >&2
    exit 1
fi

unzip -p "$apk" lib/arm64-v8a/libmagiskboot.so > "$work/magiskboot"
chmod 0755 "$work/magiskboot"
if [ ! -s "$work/magiskboot" ]; then
    echo "The Magisk APK has no arm64 magiskboot binary." >&2
    exit 1
fi

unsigned="$work/unsigned-kern-a.bin"
signed="$work/signed-kern-a.bin"
mkdir -p "$(dirname "$output")"
"$tool" merge "$source" "$patched" "$unsigned"
"$work/magiskboot" sign-chromeos "$unsigned" "$signed"
if ! "$tool" check-config "$source" "$signed"; then
    echo "Refusing to create KERN-A: the available Magisk signer dropped the ChromeOS vboot config." >&2
    echo "A vboot-aware signer is required before this output can be flashed." >&2
    exit 1
fi
if [ -b "$source" ]; then
    source_bytes=$(blockdev --getsize64 "$source")
    signed_bytes=$(stat -c %s "$signed")
    if [ "$signed_bytes" -gt "$source_bytes" ]; then
        echo "Refusing to create KERN-A: signed image ($signed_bytes bytes) exceeds $source ($source_bytes bytes)." >&2
        exit 1
    fi
fi
mv "$signed" "$output"
chmod 0644 "$output"
"$tool" extract "$output" "$work/verify" >/dev/null
test -s "$work/verify/boot.img"
sha256sum "$output" > "$output.sha256"

echo
echo "Created signed KERN-A: $output"
echo "SHA-256: $(cat "$output.sha256")"
echo
echo "Review the output before flashing. The script did not write any block device."
echo "To flash it after review:"
echo "  dd if=$output of=$source bs=4M conv=fsync"
echo "  sync"
