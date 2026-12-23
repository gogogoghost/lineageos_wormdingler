#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
set -euo pipefail

device_dir=$(cd -- "$(dirname -- "$0")" && pwd -P)
project_root=$(cd -- "$device_dir/../../.." && pwd -P)
if [[ -n "${WORMDINGLER_UBOOT_SOURCE:-}" ]]; then
    source_dir=$WORMDINGLER_UBOOT_SOURCE
elif [[ -e "$project_root/lineage/u-boot/.git" ]]; then
    source_dir=$project_root/lineage/u-boot
else
    source_dir=$project_root/u-boot
fi
build_dir=${WORMDINGLER_UBOOT_BUILD:-$project_root/out/u-boot-wormdingler}
version=${WORMDINGLER_UBOOT_VERSION:-v2025.01}
repository=$source_dir
isolated_tree=
tool_dir=
clock_patch=$device_dir/u-boot-sc7180-clock.patch
android_load_patch=$device_dir/u-boot-android-load.patch
android_size_patch=$device_dir/u-boot-android-size.patch
time_env_patch=$device_dir/u-boot-time-env.patch
fdt_handoff_patch=$device_dir/u-boot-fdt-handoff.patch
usb_fast_scan_patch=$device_dir/u-boot-usb-fast-scan.patch

if [[ ! -e "$source_dir/.git" ]]; then
    git clone --depth=1 --branch "$version" https://source.denx.de/u-boot/u-boot.git "$source_dir"
fi

cleanup() {
    if [[ -n "$isolated_tree" ]]; then
        if [[ -e "$isolated_tree/source/.git" ]]; then
            git -C "$repository" worktree remove --force "$isolated_tree/source"
        fi
        rm -rf -- "$isolated_tree"
    fi
    if [[ -n "$tool_dir" ]]; then
        rm -rf -- "$tool_dir"
    fi
}
trap cleanup EXIT
if [[ -z ${WORMDINGLER_UBOOT_SOURCE:-} ]]; then
    # Release builds start from the upstream tag even if the local cache is modified.
    isolated_tree=$(mktemp -d "${TMPDIR:-/tmp}/wormdingler-uboot.XXXXXX")
    source_dir=$isolated_tree/source
    git -C "$repository" worktree add --quiet --detach "$source_dir" "$version"
fi

# The FDT handoff patch also edits of_fixup.c. Check the GCC driver itself
# so a local tree with the old reset map cannot silently enter a build.
if ! git -C "$source_dir" apply --reverse --check \
    --include=drivers/clk/qcom/clock-sc7180.c "$clock_patch" 2>/dev/null; then
    git -C "$source_dir" apply --whitespace=nowarn "$clock_patch"
fi
if ! git -C "$source_dir" apply --reverse --check "$android_load_patch" 2>/dev/null; then
    git -C "$source_dir" apply --whitespace=nowarn "$android_load_patch"
fi
if ! git -C "$source_dir" apply --reverse --check "$android_size_patch" 2>/dev/null; then
    git -C "$source_dir" apply --whitespace=nowarn "$android_size_patch"
fi
if ! git -C "$source_dir" apply --reverse --check "$time_env_patch"; then
    git -C "$source_dir" apply --whitespace=nowarn "$time_env_patch"
fi
if ! git -C "$source_dir" apply --reverse --check "$fdt_handoff_patch"; then
    git -C "$source_dir" apply --whitespace=nowarn "$fdt_handoff_patch"
fi
if ! git -C "$source_dir" apply --reverse --check "$usb_fast_scan_patch"; then
    git -C "$source_dir" apply --whitespace=nowarn "$usb_fast_scan_patch"
fi

env_dir=$source_dir/board/google/wormdingler
# CONFIG_USE_DEFAULT_ENV_FILE translates each noncomment line into a separate entry.
awk '
    /^[[:space:]]*(#|$)/ || /^[A-Za-z_][A-Za-z0-9_]*=/ { next }
    { printf "%s:%d: expected one environment assignment per line\n", FILENAME, FNR > "/dev/stderr"; exit 1 }
' "$device_dir/u-boot.env"
mkdir -p -- "$env_dir"
cp -- "$device_dir/u-boot.env" "$env_dir/wormdingler.env"
cp -- "$device_dir/u-boot-wormdingler-source.c" "$source_dir/cmd/wormdingler_source.c"
if ! grep -Fxq 'obj-y += wormdingler_source.o' "$source_dir/cmd/Makefile"; then
    printf '\n%s\n' 'obj-y += wormdingler_source.o' >> "$source_dir/cmd/Makefile"
fi
if [[ ${WORMDINGLER_UBOOT_DEBUG:-0} == 1 ]]; then
    cp -- "$device_dir/u-boot-wormdingler-trace.c" "$source_dir/cmd/wormdingler_trace.c"
    if ! grep -Fxq 'obj-$(CONFIG_CONSOLE_RECORD) += wormdingler_trace.o' "$source_dir/cmd/Makefile"; then
        printf '\n%s\n' 'obj-$(CONFIG_CONSOLE_RECORD) += wormdingler_trace.o' >> "$source_dir/cmd/Makefile"
    fi
    sed -i 's/^boot_trace_handler=echo$/boot_trace_handler=wormdingler_trace/' "$env_dir/wormdingler.env"
fi

cross_prefix=${WORMDINGLER_CROSS_COMPILE:-}
if [[ -z "$cross_prefix" ]]; then
    cross_gcc=$(command -v aarch64-linux-gnu-gcc || true)
    if [[ -n "$cross_gcc" ]]; then
        cross_prefix=${cross_gcc%aarch64-linux-gnu-gcc}aarch64-linux-gnu-
    fi
fi
if [[ -z "$cross_prefix" ]]; then
    tool_dir=$(mktemp -d "${TMPDIR:-/tmp}/wormdingler-cross.XXXXXX")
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
# Bring up QUP UART and the Wormdingler USB hub rail before driver probing.
"$scripts_config" --file "$build_dir/.config" --enable DEBUG_UART_BOARD_INIT
# Keep startup timing available at the normal release log level.
"$scripts_config" --file "$build_dir/.config" --enable BOOTSTAGE
"$scripts_config" --file "$build_dir/.config" --enable BOOTSTAGE_REPORT
"$scripts_config" --file "$build_dir/.config" --enable BOOTSTAGE_FDT
if [[ ${WORMDINGLER_UBOOT_DEBUG:-0} == 1 ]]; then
    "$scripts_config" --file "$build_dir/.config" --enable DEBUG_UART_ANNOUNCE
    "$scripts_config" --file "$build_dir/.config" --enable CONSOLE_RECORD
    "$scripts_config" --file "$build_dir/.config" --set-val CONSOLE_RECORD_OUT_SIZE 0xF000
    "$scripts_config" --file "$build_dir/.config" --set-val LOG_DEFAULT_LEVEL 7
else
    "$scripts_config" --file "$build_dir/.config" --disable DEBUG_UART_ANNOUNCE
    "$scripts_config" --file "$build_dir/.config" --disable CONSOLE_RECORD
    "$scripts_config" --file "$build_dir/.config" --set-val LOG_DEFAULT_LEVEL 4
fi
"$scripts_config" --file "$build_dir/.config" --enable DEBUG_UART_MSM_GENI
"$scripts_config" --file "$build_dir/.config" --set-val DEBUG_UART_BASE 0xA88000
"$scripts_config" --file "$build_dir/.config" --set-val DEBUG_UART_CLOCK 14745600
"$scripts_config" --file "$build_dir/.config" --set-val BAUDRATE 115200
"$scripts_config" --file "$build_dir/.config" --enable LOG_ERROR_RETURN
"$scripts_config" --file "$build_dir/.config" --enable LOGF_FUNC
"$scripts_config" --file "$build_dir/.config" --enable LOGF_LINE
"$scripts_config" --file "$build_dir/.config" --enable CMD_TIME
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
if ! grep -Fxq 'CONFIG_DEBUG_UART_BOARD_INIT=y' "$build_dir/.config"; then
    printf 'Wormdingler requires early AP UART and USB hub initialization.\n' >&2
    exit 1
fi
make -C "$source_dir" O="$build_dir" u-boot-dtb.bin dtbs -j"${WORMDINGLER_UBOOT_JOBS:-$(nproc)}"

if [[ $(fdtget -t s "$build_dir/dts/dt.dtb" /aliases mmc1) != /soc@0/mmc@7c4000 ]]; then
    printf 'Wormdingler eMMC must match U-Boot device mmc1.\n' >&2
    exit 1
fi
fdtget "$build_dir/dts/dt.dtb" /soc@0/mmc@7c4000 non-removable >/dev/null

printf 'WORMDINGLER_UBOOT_BINARY=%q\n' "$build_dir/u-boot-dtb.bin"
printf 'WORMDINGLER_UBOOT_DTB=%q\n' "$build_dir/dts/dt.dtb"
if [[ -n "${WORMDINGLER_UBOOT_ENV_FILE:-}" ]]; then
    {
        printf 'WORMDINGLER_UBOOT_BINARY=%q\n' "$build_dir/u-boot-dtb.bin"
        printf 'WORMDINGLER_UBOOT_DTB=%q\n' "$build_dir/dts/dt.dtb"
    } > "$WORMDINGLER_UBOOT_ENV_FILE"
fi
