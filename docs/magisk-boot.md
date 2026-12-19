# Magisk 启动镜像修补

Duet 3 的启动分区名为 KERN-A，它是 ChromeOS vboot kernel partition，内部 payload 是 U-Boot FIT。它不是 Android boot.img，所以不能把 KERN-A 直接交给 Magisk App。

系统镜像内置了两个 root 脚本。它们把 KERN-A 中的 FIT kernel、ramdisk 和 DTB 组合成一个临时的标准 Android boot image，供 Magisk App 修补。合并脚本再从修补后的 Android boot image 取回这三个组件，恢复 FIT，最后调用当前 APK 中的 MagiskBoot 自动签署新的 KERN-A。用户不需要提取开发者密钥，也不需要手工调用 vboot 工具。

## 提取标准 boot.img

在设备上打开 ADB shell，进入 Magisk 授权的 root shell，然后运行：

~~~sh
su
/system/bin/wormdingler-extract-boot
~~~

默认读取 /dev/block/by-name/KERN-A，输出到 /data/local/tmp/wormdingler-boot/boot.img。也可以指定分区和输出目录：

~~~sh
/system/bin/wormdingler-extract-boot /dev/block/by-name/KERN-A /data/local/tmp/boot-work
~~~

把 boot.img 复制到电脑，在 Magisk App 中选择安装、选择并修补文件。Magisk 生成的 magisk_patched*.img 再复制回设备。这个文件仍然是临时 Android boot image，不能直接写入 KERN-A。

## 合并并生成 KERN-A

假设修补后的文件位于 /data/local/tmp/magisk_patched.img：

~~~sh
su
/system/bin/wormdingler-merge-boot /data/local/tmp/magisk_patched.img
~~~

脚本默认生成 /data/local/tmp/wormdingler-KERN-A-magisk.bin，并打印 SHA-256 和写入命令。脚本只生成文件，不会自动写入块设备。确认输出无误后才执行：

~~~sh
dd if=/data/local/tmp/wormdingler-KERN-A-magisk.bin \\
   of=/dev/block/by-name/KERN-A bs=4M conv=fsync
sync
~~~

可以通过第二、第三个参数选择输出路径和源分区：

~~~sh
/system/bin/wormdingler-merge-boot PATCHED_BOOT OUTPUT_KERN-A SOURCE_KERN-A
~~~

合并时会检查 Android boot header、ramdisk gzip、DTB、FIT 节点和输出容量。Magisk App 如果改写了无法作为 LZ4 FIT kernel 使用的内核，脚本会拒绝生成镜像。脚本还会比较输出与源 KERN-A 的 ChromeOS vboot 配置区。仅能调用 MagiskBoot `sign-chromeos` 的系统会因为该命令重建空配置区而拒绝生成输出，避免产生只有背光、无法进入 Android init 的 KERN-A。

## 重要限制

普通 Android boot image 不能直接由 Duet 3 的 Depthcharge 启动。设备仍然需要 ChromeOS vboot KERN-A，合并脚本的最后一步签名是启动格式的一部分。签名需要使用能够保留 ChromeOS vboot 配置区的 vboot signer。Magisk APK 自带的 `sign-chromeos` 只适合生成默认空配置的 ChromeOS kernel body，不能单独用于本设备的 KERN-A 合并流程。
