# 写入 USB 和 eMMC

## 写入 USB SSD

Duet 3 需启用 ChromeOS 开发者模式与外部存储引导。Linux 主机需要 `cgpt`、`resize.f2fs` 和 Python 3。紧凑 ZIP 与 `.zip.sha256` 应保存在同一目录。`write` 会覆盖指定的整块盘，执行前使用 `lsblk` 确认型号和容量，卸载该盘的分区。

```sh
writer=device/google/wormdingler/wormdingler-disk.py
package="$HOME/wormdingler-r9/lineage-24.0-wormdingler-usb-user-signed.zip"
lsblk -o NAME,SIZE,MODEL,TRAN,MOUNTPOINTS
python3 "$writer" plan "$package" /dev/sdX
mkdir -p "$HOME/.cache/wormdingler-write"
sudo env TMPDIR="$HOME/.cache/wormdingler-write" python3 "$writer" write "$package" /dev/sdX
```

写盘工具会校验 SHA-256、生成独立的磁盘与分区 UUID，并将剩余容量分给 F2FS `userdata`。当前布局包含独立的 `android_boot` 分区，U-Boot 第一阶段从这里读取标准 Android boot image。可以生成指定容量的稀疏镜像，例如 `python3 "$writer" image "$package" duet3.img --size-gib 8`。

`TMPDIR` 应指向有足够可用空间的本机文件系统。将这个镜像的 `userdata` 扩到 1 TB SSD 时，F2FS 临时镜像实际占用约 2 GiB。空间不足的 `/tmp` 可能在 `migrate_ssa` 迁移元数据时触发断言。整个扩容过程发生在写盘前。

## 在 USB 系统中操作内置 eMMC

从 USB 启动新版，完成设置向导并启用无线调试。在 Magisk 的「超级用户」页面授权 Shell（`com.android.shell`）。用 `adb devices -l` 确认 Duet 3 的序列号并设置 `serial`。

### 保留数据升级

适用于使用同一 Android 签名密钥、分区布局和加密配置的本移植旧版。预览应显示 USB 源盘、内置 eMMC 和保留的 userdata 容量。

```sh
adb -s "$serial" shell '/debug_ramdisk/su -c "/system/bin/wormdingler-install-emmc --plan-upgrade"'
adb -s "$serial" shell '/debug_ramdisk/su -c "/system/bin/wormdingler-install-emmc --upgrade"'
```

升级写入 KERN-A、android_boot 和 super，保留 GPT、分区 UUID、misc、metadata 和 userdata。三个分区经直接 I/O 回读校验后输出 `Upgrade verified`。此时关机、拔掉 USB SSD，再从 eMMC 开机。如果写入中断，可从同一个 USB 重复执行 `--upgrade`。

封装会同时校验 eMMC 安装脚本及其写入程序的双阶段分区接口。旧版脚本或写入程序需要重新生成 target-files。`--plan-upgrade` 发现原厂 eMMC 缺少 Wormdingler 六分区布局时会停止，首次迁移使用 `--install`。

### 全新安装

**`--install` 会重建整个内置 eMMC 的分区和数据，清除原系统及用户数据。** 以下命令分别用于预览和执行。

```sh
adb -s "$serial" shell '/debug_ramdisk/su -c "/system/bin/wormdingler-install-emmc --plan"'
adb -s "$serial" shell '/debug_ramdisk/su -c "/system/bin/wormdingler-install-emmc --install"'
```

安装器从正在运行的外置盘复制 KERN-A、`android_boot` 和 `super`。在外置系统中使用 Magisk 直接安装后，内置盘会收到外置盘修补后的 `android_boot`。用这条路径验收原版发布包时，在执行 `--install` 前核对这三个源分区与 ZIP 中对应文件的 SHA-256。

看到 `Installation verified` 后关机，拔掉 USB SSD，再从 eMMC 启动。Android 首次启动会创建并加密新的 F2FS 数据分区。

## 更新 Magisk

直接安装前，确认 `boot` 和 `android_boot` 解析到同一设备节点。在内置系统上预期为 `/dev/block/mmcblk1p2`，在 USB 系统上通常为 `/dev/block/sda2`。

```sh
adb -s "$serial" shell 'readlink -f /dev/block/by-name/boot; readlink -f /dev/block/by-name/android_boot'
```

r12 发布镜像漏打了这个别名。Magisk 31.1 找不到标准 `boot` 时，兼容探测会先找到 `KERN-A`。遇到这个结果应取消直接安装，先升级到带别名的镜像。只更新 U-Boot 会保留旧的 Android `vendor` 配置。
