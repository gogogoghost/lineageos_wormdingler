# Magisk 使用说明

发布包已内置 Magisk，可以在 Magisk App 中选择「安装 → 直接安装」。

## 更新 Magisk

从要更新的磁盘启动 LineageOS。确认 `boot` 和 `android_boot` 解析到同一分区。在内置系统上应是 `/dev/block/mmcblk1p2`，在 USB 系统上通常是 `/dev/block/sda2`。可用 [ADB](install.md#连接-adb) 检查。

~~~sh
adb -s "$serial" shell 'readlink -f /dev/block/by-name/boot; readlink -f /dev/block/by-name/android_boot'
~~~

确认结果后，在 Magisk App 中直接安装，并按提示重启。如果更新的是外置系统，重启时手动选择从 USB 启动。缺少 `boot` 别名的旧版本需要先更新 LineageOS，再使用 Magisk 的直接安装。

## 手动修补 Android 启动镜像

由于采用两阶段启动，U-Boot 位于 `KERN-A`，而 `android_boot` 本身就是标准的 Android 启动镜像（`ANDROID!` 格式），**无需任何提取或合并步骤**。需要手动修补文件时，直接备份并修补 `android_boot` 分区镜像即可。

### 导出 android_boot

在设备上打开 ADB shell，进入 Magisk 授权的 root shell，将 `android_boot` 导出为镜像文件。

~~~sh
/debug_ramdisk/su
dd if=/dev/block/by-name/android_boot of=/data/local/tmp/android_boot.img bs=4M
~~~

也可以用 `adb pull /data/local/tmp/android_boot.img` 复制到电脑，或直接在设备上读取。

在 Magisk App 中选择「安装 → 选择并修补一个文件」，选中 `android_boot.img`。Magisk 会生成 `magisk_patched*.img`（同样是标准 Android 启动镜像）。

### 写回 android_boot

将修补后的文件确认无误后（假设路径为 `/data/local/tmp/magisk_patched.img`），写回 `android_boot` 分区并重启。**不要写入 `KERN-A`。**

~~~sh
/debug_ramdisk/su
dd if=/data/local/tmp/magisk_patched.img of=/dev/block/by-name/android_boot bs=4M conv=fsync
sync
~~~

如果是外置 USB 系统，重启时手动选择从 USB 启动。建议在写入前保留一份原始 `android_boot.img` 备份，以便修补异常时恢复。
