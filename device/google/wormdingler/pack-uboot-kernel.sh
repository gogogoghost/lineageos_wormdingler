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
u_boot_dir=$(dirname -- "$u_boot")
if [ -n "${WORMDINGLER_MKIMAGE:-}" ]; then
    mkimage_bin=$(realpath -e -- "$WORMDINGLER_MKIMAGE")
elif command -v mkimage >/dev/null 2>&1; then
    mkimage_bin=$(command -v mkimage)
elif [ -x "$u_boot_dir/tools/mkimage" ]; then
    mkimage_bin=$u_boot_dir/tools/mkimage
else
    printf 'mkimage was not found in PATH or beside the U-Boot build.\n' >&2
    exit 1
fi
if command -v fdtget >/dev/null 2>&1; then
    compatible=$(fdtget -t s "$dtb" / compatible)
else
    if [ -n "${WORMDINGLER_DTC:-}" ]; then
        dtc_bin=$(realpath -e -- "$WORMDINGLER_DTC")
    elif command -v dtc >/dev/null 2>&1; then
        dtc_bin=$(command -v dtc)
    elif [ -x "$u_boot_dir/scripts/dtc/dtc" ]; then
        dtc_bin=$u_boot_dir/scripts/dtc/dtc
    else
        printf "dtc was not found in PATH or beside the U-Boot build.\n" >&2
        exit 1
    fi
    compatible=$($dtc_bin -I dtb -O dts -o - "$dtb" 2>/dev/null |
        sed -n 's/^[[:space:]]*compatible = "\([^"]*\)".*/\1/p' | head -n 1)
fi
case " $compatible " in
    *' google,wormdingler-sku1024 '*) ;;
    *) printf 'DTB is for %s. Expected google,wormdingler-sku1024.\n' "$compatible" >&2; exit 1 ;;
esac
keys=${WORMDINGLER_BOOT_KEYS:-/usr/share/vboot/devkeys}
verify_key=${WORMDINGLER_BOOT_VERIFY_KEY:-/usr/share/vboot/devkeys/kernel_subkey.vbpubk}
if [ ! -f "$verify_key" ]; then
    printf "Missing vboot verification key: %s\n" "$verify_key" >&2
    exit 1
fi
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
python3 - "$work_dir/u-boot.bin" "$work_dir/u-boot-payload.bin" <<'PY'
from pathlib import Path
import struct
import sys

uboot_path = Path(sys.argv[1])
payload_path = Path(sys.argv[2])
uboot = uboot_path.read_bytes()
if len(uboot) < 64 or uboot[56:60] != b"ARMd":
    raise SystemExit("U-Boot does not contain an ARM64 Linux-compatible header")

# Depthcharge enters an arm64 payload at payload + 0x40. U-Boot's PIE
# startup requires its _start to be 4 KiB aligned, so a one-instruction
# position-independent shim bridges the two entry contracts. The shim keeps
# x0 untouched because it carries Depthcharge's handoff FDT into U-Boot.
shim_offset = 0x40
uboot_offset = 0x1000
if len(uboot) + uboot_offset > 0xffffffff:
    raise SystemExit("U-Boot payload is too large")
branch_imm = (uboot_offset - shim_offset) // 4
shim = struct.pack("<I", 0x14000000 | branch_imm)
payload = bytearray(uboot_offset + len(uboot))
payload[shim_offset:shim_offset + len(shim)] = shim
payload[uboot_offset:] = uboot

# This is the outer Linux arm64 Image header consumed by Depthcharge. Its
# entry branch lands on the shim at +0x40. The U-Boot image header remains
# embedded at +0x1000 and is intentionally left unchanged.
header = bytearray(64)
struct.pack_into("<I", header, 0, 0x14000000 | (shim_offset // 4))
# Keep the U-Boot startup stack inside the memory range selected by
# Depthcharge. Its own ARM64 header advertises the effective code+BSS+stack
# footprint, which is larger than the raw file because CONFIG_INIT_SP_RELATIVE
# places the initial stack after the BSS.
uboot_image_size = struct.unpack_from("<Q", uboot, 16)[0]
image_size = max(len(payload), uboot_offset + uboot_image_size)
struct.pack_into("<Q", header, 16, image_size)
struct.pack_into("<Q", header, 24, 1 << 3)
header[56:60] = b"ARM\x64"
payload[:64] = header
payload_path.write_bytes(payload)
PY
cat > "$work_dir/kernel.its" <<'FIT'
/dts-v1/;
/ {
    description = "Wormdingler U-Boot first stage";
    #address-cells = <1>;
    images {
        kernel {
            data = /incbin/("u-boot-payload.bin");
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
"$mkimage_bin" -f kernel.its kernel.itb
printf 'boot\n' > bootloader.bin
# Depthcharge expands %U to the KERN-A partition GUID in /chosen/bootargs.
printf '%s %s\n' "$(cat -- "$config")" 'wormdingler.kern_guid=%U' > bootargs.txt
futility vbutil_kernel --pack vmlinuz.kpart --keyblock "$keys/kernel.keyblock" --signprivate "$keys/kernel_data_key.vbprivk" --version 1 --arch aarch64 --config bootargs.txt --bootloader bootloader.bin --vmlinuz kernel.itb
futility vbutil_kernel --verify "$work_dir/vmlinuz.kpart" --signpubkey "$verify_key"
mkdir -p -- "$(dirname -- "$output")"
ln -T -- "$work_dir/vmlinuz.kpart" "$output"
