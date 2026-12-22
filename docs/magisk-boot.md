# Magisk 使用说明

发布包已内置 Magisk。使用 r15 时，可以在 Magisk App 中选择「安装 → 直接安装」。

## 更新 Magisk

从要更新的磁盘启动 LineageOS。确认 `boot` 和 `android_boot` 解析到同一分区。在内置系统上应是 `/dev/block/mmcblk1p2`，在 USB 系统上通常是 `/dev/block/sda2`。可用 [ADB](install.md#连接-adb) 检查。

~~~sh
adb -s "$serial" shell 'readlink -f /dev/block/by-name/boot; readlink -f /dev/block/by-name/android_boot'
~~~

确认结果后，在 Magisk App 中直接安装，并按提示重启。如果更新的是外置系统，重启时手动选择从 USB 启动。缺少 `boot` 别名的旧版本需要先更新 LineageOS，再使用 Magisk 的直接安装。

## 手动修补 Android 启动镜像

U-Boot 位于 KERN-A，Magisk 使用的标准 Android 启动镜像位于同一磁盘的 `android_boot`。需要手动修补文件时，可以使用设备内置的提取和合并工具。

### 提取标准 boot.img

在设备上打开 ADB shell，进入 Magisk 授权的 root shell，再运行提取工具。

~~~sh
/debug_ramdisk/su
/system/bin/wormdingler-extract-boot
~~~

脚本默认读取 `/dev/block/by-name/android_boot`，输出到 `/data/local/tmp/wormdingler-boot/boot.img`。也可以指定分区和输出目录。

~~~sh
/system/bin/wormdingler-extract-boot /dev/block/by-name/android_boot /data/local/tmp/boot-work
~~~

把 boot.img 复制到电脑，在 Magisk App 中选择安装、选择并修补文件。Magisk 生成的 magisk_patched*.img 再复制回设备。这个文件仍然是临时 Android boot image。

### 合并并写回 android_boot

以下命令以 `/data/local/tmp/magisk_patched.img` 为修补文件的路径。

~~~sh
/debug_ramdisk/su
/system/bin/wormdingler-merge-boot /data/local/tmp/magisk_patched.img
~~~

脚本默认生成 `/data/local/tmp/wormdingler-android_boot-magisk.img`，并打印 SHA-256 和写入命令。确认输出及目标分区后，手动写回。

~~~sh
dd if=/data/local/tmp/wormdingler-android_boot-magisk.img of=/dev/block/by-name/android_boot bs=4M conv=fsync
sync
~~~

可以通过第二、第三个参数选择输出路径和源分区。

~~~sh
/system/bin/wormdingler-merge-boot PATCHED_BOOT OUTPUT_BOOT SOURCE_BOOT
~~~

合并时会检查 Android boot header、内核、DTB 和输出容量。Magisk App 如果改写了内核或 DTB，脚本会拒绝生成输出，避免破坏当前设备的启动链。
