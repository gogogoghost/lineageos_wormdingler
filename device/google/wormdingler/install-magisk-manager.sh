#!/system/bin/sh
# SPDX-License-Identifier: Apache-2.0
set -eu

marker=/data/adb/wormdingler-manager-installed
apk=/product/etc/wormdingler/magisk-manager.payload
package=com.topjohnwu.magisk

[ ! -f "$marker" ] || exit 0

case "$(cmd package path --user 0 "$package" 2>/dev/null || true)" in
    package:/data/app/*)
        touch "$marker"
        exit 0
        ;;
    package:*)
        log -t WormdinglerMagisk -p e "Remove the system copy of $package before provisioning"
        exit 1
        ;;
esac

size=$(stat -c %s "$apk")
if cmd package install --user 0 --install-location 1 -S "$size" < "$apk"; then
    touch "$marker"
    log -t WormdinglerMagisk "Installed $package for the device owner"
else
    log -t WormdinglerMagisk -p e "Failed to install $package"
    exit 1
fi
