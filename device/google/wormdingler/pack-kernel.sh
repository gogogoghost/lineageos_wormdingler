#!/bin/sh
# SPDX-License-Identifier: Apache-2.0
# Build a ChromeOS development-mode kernel partition for SKU 1024.
set -eu

if [ "$#" -ne 4 ]; then
    printf 'Usage: %s Image board.dtb ramdisk.img vmlinuz.kpart\n' "$0" >&2
    exit 2
fi

device_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
kernel=$(realpath -e -- "$1")
dtb=$(realpath -e -- "$2")
ramdisk=$(realpath -e -- "$3")
output=$(realpath -e -- "$(dirname -- "$4")")/$(basename -- "$4")
if [ ! -s "$kernel" ] || [ ! -s "$dtb" ] || [ ! -s "$ramdisk" ]; then
    printf 'Image, DTB and ramdisk must be nonempty files.\n' >&2
    exit 1
fi

compatible=$(fdtget -t s "$dtb" / compatible)
case " $compatible " in
    *' google,wormdingler-sku1024 '*) ;;
    *) printf 'DTB is for %s. Expected google,wormdingler-sku1024.\n' "$compatible" >&2; exit 1 ;;
esac

devkeys=/usr/share/vboot/devkeys
keys=${WORMDINGLER_BOOT_KEYS:-$devkeys}
work_dir=$(mktemp -d -- "$(dirname -- "$output")/.wormdingler-fit.XXXXXX")
cleanup() {
    cd -- "$device_dir"
    for file in "$work_dir"/*; do
        if [ -f "$file" ] || [ -L "$file" ]; then
            rm -- "$file"
        fi
    done
    rmdir -- "$work_dir"
}
trap cleanup EXIT
cd -- "$work_dir"
lz4 -9 -f "$kernel" Image.lz4
ln -s -- "$dtb" board.dtb
ln -s -- "$ramdisk" ramdisk.img

cat > kernel.its <<'FIT'
/dts-v1/;
/ {
    description = "Chromebook Duet 3 SKU 1024";
    #address-cells = <1>;
    images {
        kernel {
            data = /incbin/("Image.lz4");
            type = "kernel_noload";
            arch = "arm64";
            os = "linux";
            compression = "lz4";
            load = <0>;
            entry = <0>;
            hash { algo = "crc32"; };
        };
        ramdisk {
            data = /incbin/("ramdisk.img");
            type = "ramdisk";
            arch = "arm64";
            os = "linux";
            compression = "none";
            hash { algo = "crc32"; };
        };
        fdt {
            data = /incbin/("board.dtb");
            type = "flat_dt";
            arch = "arm64";
            compression = "none";
            hash { algo = "crc32"; };
        };
    };
    configurations {
        default = "wormdingler";
        wormdingler {
            compatible = "google,wormdingler-sku1024";
            kernel = "kernel";
            ramdisk = "ramdisk";
            fdt = "fdt";
        };
    };
};
FIT

mkimage -f kernel.its kernel.itb
printf 'boot\n' > bootloader.bin
# Keep early errors visible without streaming informational messages to the AP UART.
console_loglevel=${WORMDINGLER_CONSOLE_LOGLEVEL:-4}
case "$console_loglevel" in
    [0-7]) ;;
    *) printf '%s\n' 'Invalid kernel console log level.' >&2; exit 2 ;;
esac
cmdline=$(sed "s/ loglevel=[0-7] / loglevel=$console_loglevel /" "$device_dir/kernel-cmdline.txt")
if [ "${WORMDINGLER_SERIAL_CONSOLE:-1}" = 0 ]; then
    cmdline=$(printf '%s\n' "$cmdline" | sed 's/^earlycon console=ttyMSM0,115200n8 /quiet console=tty0 /')
fi
if [ "${WORMDINGLER_SERIAL_SHELL:-0}" = 1 ]; then
    # Enable the AOSP debug shell on /dev/console, which is routed to the AP UART.
    cmdline="$cmdline androidboot.console=console androidboot.serialconsole=1"
fi
if [ "${WORMDINGLER_CRASH_SERIAL:-0}" = 1 ]; then
    cmdline="$cmdline androidboot.wormdingler_crash_serial=1"
fi
printf '%s\n' "$cmdline" > kernel-cmdline.txt
futility vbutil_kernel --pack vmlinuz.kpart \
    --keyblock "$keys/kernel.keyblock" \
    --signprivate "$keys/kernel_data_key.vbprivk" \
    --version 1 --arch aarch64 \
    --config kernel-cmdline.txt \
    --bootloader bootloader.bin --vmlinuz kernel.itb
verify_key=$keys/kernel_subkey.vbpubk
[ -r "$verify_key" ] || verify_key=$devkeys/kernel_subkey.vbpubk
futility vbutil_kernel --verify vmlinuz.kpart \
    --signpubkey "$verify_key"
ln -T -- vmlinuz.kpart "$output"
