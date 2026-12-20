# Magisk 启动镜像修补

Duet 3 的启动分区名为 KERN-A，它是 ChromeOS vboot kernel partition，内部 payload 是 U-Boot 第一阶段。标准 Android boot image 位于独立的 android_boot 分区，所以不能把 KERN-A 直接交给 Magisk App。

系统镜像内置的 root 脚本从 android_boot 分区提取标准 boot image，供 Magisk App 修补。合并脚本只更新 android_boot，不会改动已经通过 vboot 校验的 KERN-A。用户不需要提取开发者密钥，也不需要手工调用 vboot 工具。

## 提取标准 boot.img

在设备上打开 ADB shell，进入 Magisk 授权的 root shell，然后运行

~~~sh
su
/system/bin/wormdingler-extract-boot
~~~

脚本默认读取 /dev/block/by-name/android_boot，输出到 /data/local/tmp/wormdingler-boot/boot.img。也可以指定分区和输出目录

~~~sh
/system/bin/wormdingler-extract-boot /dev/block/by-name/android_boot /data/local/tmp/boot-work
~~~

把 boot.img 复制到电脑，在 Magisk App 中选择安装、选择并修补文件。Magisk 生成的 magisk_patched*.img 再复制回设备。这个文件仍然是临时 Android boot image。

## 合并并生成 android_boot

假设修补后的文件位于 /data/local/tmp/magisk_patched.img

~~~sh
su
/system/bin/wormdingler-merge-boot /data/local/tmp/magisk_patched.img
~~~

脚本默认生成 /data/local/tmp/wormdingler-android_boot-magisk.img，并打印 SHA-256 和写入命令。脚本只生成文件，不会自动写入块设备。确认输出无误后才执行

~~~sh
dd if=/data/local/tmp/wormdingler-android_boot-magisk.img    of=/dev/block/by-name/android_boot bs=4M conv=fsync
sync
~~~

可以通过第二、第三个参数选择输出路径和源分区

~~~sh
/system/bin/wormdingler-merge-boot PATCHED_BOOT OUTPUT_BOOT SOURCE_BOOT
~~~

合并时会检查 Android boot header、内核、DTB 和输出容量。Magisk App 如果改写了内核或 DTB，脚本会拒绝生成输出，避免破坏当前设备的启动链。

## 重要限制

普通 Android boot image 由 U-Boot 第二阶段加载。设备仍然需要 ChromeOS vboot KERN-A，但 Magisk 更新不再触碰 KERN-A 的签名和配置区。
