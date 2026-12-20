# 两阶段启动链

Duet 3 的 ChromeOS 开发者模式仍然从 vboot `KERN-A` 启动。`KERN-A` 现在只承载带 Wormdingler DTB 的 U-Boot 第一阶段，U-Boot 再按固定优先级读取名为 `android_boot` 的 Android boot image，并执行标准 Android 第二阶段。

USB 启动时，U-Boot 先扫描 USB SCSI 磁盘上的 `android_boot`，找不到时再检查 eMMC。同一分区布局可以用于 eMMC，布局顺序为 `KERN-A`、`android_boot`、`misc`、`metadata`、`super`、`userdata`。

这让 Magisk 只需要修补标准 Android boot image。更新 Magisk 时不需要重新签署或重建 `KERN-A`，也不会改动 U-Boot 第一阶段。设备内的提取和合并脚本默认操作 `/dev/block/by-name/android_boot`，输出文件仍需人工复核后写回该分区。

U-Boot 构建脚本使用官方 U-Boot v2025.01，并要求输出的 `u-boot-dtb.bin` 作为 vboot 主体。FIT 容器不能放在 vboot 主体最外层，因为 ChromeOS 启动固件会直接跳转到主体地址。
