#!/system/bin/sh
# SPDX-License-Identifier: Apache-2.0

set -eu
export PATH=/system/bin:/system/xbin LC_ALL=C

alignment=8192  # 4 MiB in 512-byte sectors, as in wormdingler-disk.py.

fail() {
    printf '%s\n' "$*" >&2
    exit 1
}

partition_field() {
    awk -F= -v key="$2" '$1 == key { print $2 }' "$1/uevent"
}

check_upgrade_layout() {
    sgdisk --verify "$target" || fail 'The existing eMMC GPT did not pass verification.'
    index=1
    for label in KERN-A android_boot misc metadata super userdata; do
        source_part="$source_sys/${source##*/}$index"
        target_part="$target_sys/${target##*/}p$index"
        [ -r "$target_part/uevent" ] && [ "$(partition_field "$target_part" PARTNAME)" = "$label" ] ||
            fail "The existing eMMC does not have the expected $label partition."
        [ -n "$(partition_field "$target_part" PARTUUID)" ] || fail "Missing eMMC $label UUID."
        [ "$(cat "$target_part/start")" = "$(cat "$source_part/start")" ] ||
            fail "The eMMC and USB $label offsets differ."
        [ -z "$(ls -A "$target_part/holders")" ] || fail "The eMMC $label partition is in use."
        target_size=$(cat "$target_part/size")
        if [ "$label" = userdata ]; then
            [ "$target_size" -ge 8388608 ] && [ "$target_size" -le "$((end - userdata))" ] ||
                fail 'The existing eMMC userdata size is invalid.'
        else
            [ "$target_size" = "$(cat "$source_part/size")" ] ||
                fail "The eMMC and USB $label sizes differ."
        fi
        index=$((index + 1))
    done
    target_boot_uuid=$(partition_field "$target_sys/${target##*/}p1" PARTUUID | tr '[:upper:]' '[:lower:]')
    [ "$target_boot_uuid" != "$uuid" ] || fail 'The USB and eMMC KERN-A UUIDs must be different.'
}

create_gpt() {
    # Android mksh uses 32-bit arithmetic, even on this 64-bit device.
    capacity_bytes=$(awk -v sectors="$capacity" 'BEGIN { printf "%.0f\n", sectors * 512 }')
    truncate -s "$capacity_bytes" "$work/gpt"
    # Match the ChromeOS GPT types and attributes set by the Linux disk writer.
    sgdisk --clear --set-alignment=1 \
        --new="1:$kernel:$((android_boot - 1))" --change-name=1:KERN-A --typecode=1:7f00 \
        --attributes=1:=:0x010f000000000000 \
        --new="2:$android_boot:$((misc - 1))" --change-name=2:android_boot --typecode=2:8300 \
        --new="3:$misc:$((metadata - 1))" --change-name=3:misc --typecode=3:8300 \
        --new="4:$metadata:$((super - 1))" --change-name=4:metadata --typecode=4:8300 \
        --new="5:$super:$((userdata - 1))" --change-name=5:super --typecode=5:8300 \
        --new="6:$userdata:$((end - 1))" --change-name=6:userdata --typecode=6:8300 \
        "$work/gpt"
    # Mirror cgpt boot -p -i 1 by writing KERN-A's new GUID into the protective MBR.
    dd if="$work/gpt" of="$work/gpt" bs=1 skip=1040 seek=424 count=16 conv=notrunc status=none
    sgdisk --verify "$work/gpt"
}

main() {
    [ "$#" = 1 ] || fail 'Usage: wormdingler-install-emmc --plan | --install | --plan-upgrade | --upgrade'
    case "$1" in
        --plan|--install|--plan-upgrade|--upgrade) ;;
        *) fail 'Usage: wormdingler-install-emmc --plan | --install | --plan-upgrade | --upgrade' ;;
    esac
    [ "$(id -u)" = 0 ] || fail 'Run this command through Magisk su in an authorized ADB shell.'
    [ "$(getprop ro.product.device)" = wormdingler ] || fail 'This installer requires Wormdingler.'
    uuid=$(getprop ro.boot.boot_part_uuid | tr '[:upper:]' '[:lower:]')
    [ -n "$uuid" ] || fail 'The boot partition UUID is missing.'
    super_node=$(readlink -f /dev/block/by-name/super)
    [ -b "$super_node" ] || fail 'The running Android super partition was not found.'
    source_partition=$(readlink -f "/sys/class/block/${super_node##*/}")
    source_sys=${source_partition%/*}
    case "$source_sys" in
        */usb[0-9]*/*) ;;
        *) fail 'Boot this LineageOS image from USB before installing to eMMC.' ;;
    esac
    source=/dev/block/${source_sys##*/}
    [ "$(cat "$source_sys/queue/logical_block_size")" = 512 ] || fail 'USB sectors must be 512 bytes.'

    offset=$alignment
    index=1
    for label in KERN-A android_boot misc metadata super userdata; do
        part="$source_sys/${source##*/}$index"
        [ "$(partition_field "$part" PARTNAME)" = "$label" ] || fail "Unexpected USB partition $index."
        [ "$(cat "$part/start")" = "$offset" ] || fail "Unexpected start of USB $label."
        case "$label" in
            KERN-A)
                boot_uuid=$(partition_field "$part" PARTUUID | tr '[:upper:]' '[:lower:]')
                [ "$boot_uuid" = "$uuid" ] || fail 'USB KERN-A does not match the boot UUID.'
                kernel=$offset ;;
            android_boot) android_boot=$offset ;;
            misc) misc=$offset ;;
            metadata) metadata=$offset ;;
            super)
                [ "$part" = "$source_partition" ] || fail 'USB super does not match the running system.'
                super=$offset ;;
            userdata) userdata=$offset ;;
        esac
        size=$(cat "$part/size")
        [ "$size" -gt 0 ] && [ "$((size % alignment))" = 0 ] || fail "Invalid USB $label size."
        offset=$((offset + size))
        index=$((index + 1))
    done

    target=
    for block in /sys/class/block/mmcblk*; do
        case "${block##*/}" in
            mmcblk[0-9]|mmcblk[0-9][0-9]) ;;
            *) continue ;;
        esac
        case "$(readlink -f "$block")" in
            */7c4000.mmc/*) ;;
            *) continue ;;
        esac
        [ "$(cat "$block/device/type")" = MMC ] || continue
        [ -z "$target" ] || fail 'More than one internal eMMC was found.'
        target=/dev/block/${block##*/}
        target_sys=$block
    done
    [ -n "$target" ] && [ -b "$target" ] || fail 'The internal eMMC was not found.'
    [ "$(cat "$target_sys/queue/logical_block_size")" = 512 ] || fail 'eMMC sectors must be 512 bytes.'
    capacity=$(cat "$target_sys/size")
    end=$(awk -v cap="$capacity" -v align="$alignment" 'BEGIN { printf "%.0f\n", int((cap - align) / align) * align }')
    awk -v end="$end" -v userdata="$userdata" 'BEGIN { exit !(end - userdata >= 8388608) }' ||
        fail 'eMMC must have at least 4 GiB available for userdata.'

    printf 'Running USB system: %s\nInternal target:    %s (%s MiB)\n' \
        "$source" "$target" "$((capacity / 2048))"
    case "$1" in
        --plan-upgrade|--upgrade)
            check_upgrade_layout
            printf 'Preserved userdata: %s MiB\n' "$((target_size / 2048))"
            printf '%s\n' 'Upgrade replaces KERN-A, android_boot and super. It preserves GPT, misc, metadata and userdata.'
            [ "$1" = --upgrade ] || return 0
            [ "$(getprop sys.boot_completed)" = 1 ] || fail 'Finish booting into Android before upgrading.'
            wormdingler-install-emmc-write --upgrade "$source" "$target" \
                "$capacity" "$kernel" "$android_boot" "$misc" "$metadata" "$super" "$userdata"
            printf '%s\n' 'Upgrade verified. Shut down Android, remove the USB drive, then power on.'
            return 0
            ;;
    esac
    printf 'New userdata:       %s MiB\n' "$(((end - userdata) / 2048))"
    printf '%s\n' 'Installation replaces the entire internal eMMC and starts with fresh Android data.'
    [ "$1" = --install ] || return 0
    [ "$(getprop sys.boot_completed)" = 1 ] || fail 'Finish booting into Android before installing.'

    umask 077
    # Keep the sparse GPT and fresh metadata files on the USB system's data partition.
    work=$(mktemp -d /data/local/tmp/wormdingler-emmc.XXXXXX)
    trap 'rm -rf -- "$work"' EXIT
    trap 'exit 1' HUP INT TERM
    create_gpt
    truncate -s "$(((super - metadata) * 512))" "$work/metadata"
    mke2fs -q -F -t ext4 -b 4096 -L metadata -E lazy_itable_init=0,lazy_journal_init=0 "$work/metadata"

    wormdingler-install-emmc-write "$source" "$target" "$work/gpt" "$work/metadata" \
        "$capacity" "$kernel" "$android_boot" "$misc" "$metadata" "$super" "$userdata"
    printf '%s\n' 'Installation verified. Shut down Android, remove the USB drive, then power on.'
}

main "$@"
