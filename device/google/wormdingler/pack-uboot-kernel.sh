#!/bin/sh
# SPDX-License-Identifier: Apache-2.0
set -eu

if [ "$#" -ne 4 ]; then
    printf 'Usage: %s U_BOOT_DTB DTB CONFIG OUTPUT_KPART\n' "$0" >&2
    exit 2
fi
device_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
u_boot=$(realpath -e -- "$1")
dtb=$(realpath -e -- "$2")
config=$(realpath -e -- "$3")
output=$(realpath -m -- "$4")
[ -s "$u_boot" ] && [ -s "$dtb" ] && [ -s "$config" ] || exit 1
compatible=$(fdtget -t s "$dtb" / compatible)
case " $compatible " in
    *' google,wormdingler-sku1024 '*) ;;
    *) printf 'DTB is for %s. Expected google,wormdingler-sku1024.\n' "$compatible" >&2; exit 1 ;;
esac
devkeys=/usr/share/vboot/devkeys
keys=${WORMDINGLER_BOOT_KEYS:-$devkeys}
work_dir=$(mktemp -d -- "$(dirname -- "$output")/.wormdingler-uboot.XXXXXX")
cleanup() {
    cd -- "$device_dir"
    for file in "$work_dir"/*; do
        if [ -f "$file" ] || [ -L "$file" ]; then rm -- "$file"; fi
    done
    rmdir -- "$work_dir"
}
trap cleanup EXIT
cp -- "$u_boot" "$work_dir/u-boot.bin"
cp -- "$dtb" "$work_dir/board.dtb"
python3 - "$work_dir/u-boot.bin" <<'PY'
from pathlib import Path
import struct
import sys

path = Path(sys.argv[1])
data = bytearray(path.read_bytes())
if len(data) < 64 or data[56:60] != b"ARMd":
    raise SystemExit("U-Boot does not contain an ARM64 Linux-compatible header")
# Depthcharge uses this header to choose a safe relocation address before
# handing control to the FIT kernel node. U-Boot itself is position independent.
struct.pack_into("<Q", data, 8, 0)
struct.pack_into("<Q", data, 16, len(data))
struct.pack_into("<Q", data, 24, 1 << 3)
path.write_bytes(data)
PY
cat > "$work_dir/kernel.its" <<'FIT'
/dts-v1/;
/ {
    description = "Wormdingler U-Boot first stage";
    #address-cells = <1>;
    images {
        kernel {
            data = /incbin/("u-boot.bin");
            type = "kernel_noload";
            arch = "arm64";
            os = "linux";
            compression = "none";
            load = <0>;
            entry = <0>;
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
            fdt = "fdt";
        };
    };
};
FIT
cd -- "$work_dir"
mkimage -f kernel.its kernel.itb
printf 'boot\n' > bootloader.bin
futility vbutil_kernel --pack vmlinuz.kpart --keyblock "$keys/kernel.keyblock" --signprivate "$keys/kernel_data_key.vbprivk" --version 1 --arch aarch64 --config "$config" --bootloader bootloader.bin --vmlinuz kernel.itb
futility vbutil_kernel --verify "$work_dir/vmlinuz.kpart" --signpubkey "$devkeys/kernel_subkey.vbpubk"
mkdir -p -- "$(dirname -- "$output")"
ln -T -- "$work_dir/vmlinuz.kpart" "$output"
