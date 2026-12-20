#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
set -euo pipefail

device_dir=$(cd -- "$(dirname -- "$0")" && pwd -P)
project_root=$(cd -- "$device_dir/../../.." && pwd -P)
if [[ -n "${WORMDINGLER_UBOOT_SOURCE:-}" ]]; then
    source_dir=$WORMDINGLER_UBOOT_SOURCE
elif [[ -d "$project_root/lineage/u-boot/.git" ]]; then
    source_dir=$project_root/lineage/u-boot
else
    source_dir=$project_root/u-boot
fi
build_dir=${WORMDINGLER_UBOOT_BUILD:-$source_dir/build/wormdingler}
version=${WORMDINGLER_UBOOT_VERSION:-v2025.01}
clock_patch=$device_dir/u-boot-sc7180-clock.patch
android_load_patch=$device_dir/u-boot-android-load.patch
android_size_patch=$device_dir/u-boot-android-size.patch

if [[ ! -d "$source_dir/.git" ]]; then
    git clone --depth=1 --branch "$version" https://source.denx.de/u-boot/u-boot.git "$source_dir"
fi

if ! grep -q 'config CLK_QCOM_SC7180' "$source_dir/drivers/clk/qcom/Kconfig"; then
    git -C "$source_dir" apply --whitespace=nowarn "$clock_patch"
fi
if ! grep -q 'board-provided scratch address' "$source_dir/boot/image-android.c"; then
    git -C "$source_dir" apply --whitespace=nowarn "$android_load_patch"
fi
if ! grep -q 'abootimg_get_size' "$source_dir/cmd/abootimg.c"; then
    git -C "$source_dir" apply --whitespace=nowarn "$android_size_patch"
fi

env_dir=$source_dir/board/google/wormdingler
mkdir -p -- "$env_dir"
cp -- "$device_dir/u-boot.env" "$env_dir/wormdingler.env"

cross_prefix=${WORMDINGLER_CROSS_COMPILE:-}
if [[ -z "$cross_prefix" ]]; then
    cross_gcc=$(command -v aarch64-linux-gnu-gcc || true)
    if [[ -n "$cross_gcc" ]]; then
        cross_prefix=${cross_gcc%aarch64-linux-gnu-gcc}aarch64-linux-gnu-
    fi
fi
if [[ -z "$cross_prefix" ]]; then
    tool_dir=$(mktemp -d "${TMPDIR:-/tmp}/wormdingler-cross.XXXXXX")
    trap 'rm -rf -- "$tool_dir"' EXIT
    for tool in gcc ld ar nm objcopy objdump readelf strip; do
        case "$tool" in
            gcc) source_tool=clang ;;
            ld) source_tool=ld.lld ;;
            ar) source_tool=llvm-ar ;;
            nm) source_tool=llvm-nm ;;
            objcopy) source_tool=llvm-objcopy ;;
            objdump) source_tool=llvm-objdump ;;
            readelf) source_tool=llvm-readelf ;;
            strip) source_tool=llvm-strip ;;
        esac
        ln -sf -- "$(command -v "$source_tool")" "$tool_dir/aarch64-linux-gnu-$tool"
    done
    cross_prefix=$tool_dir/aarch64-linux-gnu-
fi

export ARCH=arm64
export CROSS_COMPILE="$cross_prefix"
export CC=${CC:-clang}
export LD=${LD:-ld.lld}
export AR=${AR:-llvm-ar}
export NM=${NM:-llvm-nm}
export OBJCOPY=${OBJCOPY:-llvm-objcopy}
export OBJDUMP=${OBJDUMP:-llvm-objdump}
export STRIP=${STRIP:-llvm-strip}

make -C "$source_dir" O="$build_dir" mrproper
make -C "$source_dir" O="$build_dir" qcom_defconfig
scripts_config="$source_dir/scripts/config"
"$scripts_config" --file "$build_dir/.config" --set-str DEFAULT_DEVICE_TREE qcom/sc7180-trogdor-wormdingler-rev1-boe
"$scripts_config" --file "$build_dir/.config" --set-str DEFAULT_ENV_FILE board/google/wormdingler/wormdingler.env
"$scripts_config" --file "$build_dir/.config" --set-val FASTBOOT_BUF_ADDR 0xB0000000
"$scripts_config" --file "$build_dir/.config" --set-val FASTBOOT_BUF_SIZE 0x07000000
"$scripts_config" --file "$build_dir/.config" --enable DEBUG_UART
"$scripts_config" --file "$build_dir/.config" --disable DEBUG_UART_ANNOUNCE
"$scripts_config" --file "$build_dir/.config" --disable DEBUG_UART_BOARD_INIT
"$scripts_config" --file "$build_dir/.config" --enable DEBUG_UART_MSM_GENI
"$scripts_config" --file "$build_dir/.config" --set-val DEBUG_UART_BASE 0xA88000
"$scripts_config" --file "$build_dir/.config" --set-val DEBUG_UART_CLOCK 14745600
"$scripts_config" --file "$build_dir/.config" --set-val BAUDRATE 115200
"$scripts_config" --file "$build_dir/.config" --set-val LOG_DEFAULT_LEVEL 4
"$scripts_config" --file "$build_dir/.config" --enable LOG_ERROR_RETURN
"$scripts_config" --file "$build_dir/.config" --enable LOGF_FUNC
"$scripts_config" --file "$build_dir/.config" --enable LOGF_LINE
for symbol in USE_DEFAULT_ENV_FILE ANDROID_BOOT_IMAGE CMD_ABOOTIMG CMD_BCB CMD_PART CMD_MMC CMD_SCSI CMD_USB CMD_FASTBOOT FASTBOOT USB_GADGET USB_GADGET_DOWNLOAD USB_FUNCTION_FASTBOOT USB_STORAGE USB_ONBOARD_HUB CMD_FS_GENERIC BOOTSTD_FULL CLK_QCOM_SC7180 PHY_QCOM_QMP_SC7180; do
    "$scripts_config" --file "$build_dir/.config" --enable "$symbol"
done

# The SC7180 U-Boot device tree carries Linux IOMMU bindings, while this
# first-stage build has no ARM SMMU driver. Let pre-relocation devices probe
# without failing the GENI QUP parent on the missing IOMMU provider.
"$scripts_config" --file "$build_dir/.config" --disable IOMMU
for symbol in DISPLAY_CPUINFO BOOTMETH_ANDROID EFI_LOADER EFI_LOADER_HII EFI_DEVICE_PATH_TO_TEXT BOOTMETH_EFI BOOTMETH_EFI_MGR CMD_BOOTEFI CMD_BOOTEFI_HELLO EFI_UNICODE_COLLATION; do
    "$scripts_config" --file "$build_dir/.config" --disable "$symbol"
done
make -C "$source_dir" O="$build_dir" olddefconfig
make -C "$source_dir" O="$build_dir" u-boot-dtb.bin dtbs -j"${WORMDINGLER_UBOOT_JOBS:-$(nproc)}"

printf 'WORMDINGLER_UBOOT_BINARY=%q\n' "$build_dir/u-boot-dtb.bin"
printf 'WORMDINGLER_UBOOT_DTB=%q\n' "$build_dir/dts/dt.dtb"
if [[ -n "${WORMDINGLER_UBOOT_ENV_FILE:-}" ]]; then
    {
        printf 'WORMDINGLER_UBOOT_BINARY=%q\n' "$build_dir/u-boot-dtb.bin"
        printf 'WORMDINGLER_UBOOT_DTB=%q\n' "$build_dir/dts/dt.dtb"
    } > "$WORMDINGLER_UBOOT_ENV_FILE"
fi
