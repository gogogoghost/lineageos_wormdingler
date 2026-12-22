# 安装 LineageOS

本指南适用于 Lenovo Chromebook Duet 3（`wormdingler`）。可以从外置 USB SSD 运行 LineageOS，完成首次设置后也可以安装到内置 eMMC。

## 1. 准备设备和安装包

- 准备一台 Linux 电脑、一块可清空的 USB SSD 和 USB-C 转接线或硬盘盒。写盘需要 Python 3、`cgpt` 和 `resize.f2fs`。在 Debian 上可用 `sudo apt install python3 cgpt f2fs-tools` 安装。
- 备份 Chromebook 和 SSD 上需要保留的数据。首次启用开发者模式会清除 ChromeOS 用户数据，写盘会覆盖整个 SSD。
- 让 Chromebook 进入[开发者模式](https://www.chromium.org/chromium-os/developer-library/guides/device/developer-mode/)。在仍能进入 ChromeOS 时，在开发者 shell 运行 `sudo crossystem dev_boot_usb=1` 启用外部存储引导。
- 从 [r15 发布页](https://github.com/gogogoghost/lineageos_wormdingler/releases/tag/r15)下载 ZIP 和同名的 `.zip.sha256`，将两者放在同一目录。ZIP 可以直接交给项目里的写盘脚本。

GitHub Release 页面也显示每个附件的 SHA-256。只有 ZIP 时，从发布页复制 ZIP 的摘要（64 个十六进制字符），在下载目录生成脚本所需的校验文件。

```sh
name=lineage-24.0-wormdingler-usb-user-signed.zip
digest='替换为 Release 页面显示的 ZIP 摘要'
echo "$digest  $name" > "$name.sha256"
sha256sum -c "$name.sha256"
```

如需验证发布签名，在同一目录下载 `.zip.sig` 和 `release-public.pem`，使用 OpenSSL 验证。

```sh
name=lineage-24.0-wormdingler-usb-user-signed.zip
openssl dgst -sha256 -verify release-public.pem -signature "$name.sig" "$name"
```

## 2. 写入并从 USB 启动

写盘脚本随项目源码提供。可以从发布页下载 `Source code (zip)` 并解压，在 Linux 电脑上打开解压后的项目根目录。连接 SSD 后，用 `lsblk -o NAME,SIZE,MODEL,TRAN,MOUNTPOINTS` 确认整盘名称、型号和容量，卸载 SSD 上已经挂载的分区。把下列命令中的 `package` 改成安装包 ZIP 的实际路径，把 `disk` 改成你的 SSD 整盘设备名。

```sh
writer=device/google/wormdingler/wormdingler-disk.py
package="$HOME/Downloads/lineage-24.0-wormdingler-usb-user-signed.zip"
disk=/dev/sdX
python3 "$writer" plan "$package" "$disk"
```

确认预览里的目标和容量对应外置 SSD 后，再执行写入。

```sh
mkdir -p "$HOME/.cache/wormdingler-write"
sudo env TMPDIR="$HOME/.cache/wormdingler-write" python3 "$writer" write "$package" "$disk"
```

看到 `Finished writing` 后，把 SSD 接到 Chromebook。在开发者模式启动菜单选择「从外部磁盘启动」（Boot from external disk），等待 Android 首次设置。日常也可以用这个方式从 USB 启动。

写盘工具会把剩余容量分给数据分区。扩容 1 TB SSD 时，临时文件约占 2 GiB。如果 F2FS 扩容报空间不足或出现 `migrate_ssa` 错误，将 `TMPDIR` 改到有足够空间的本机磁盘后重试。

## 3. 安装到内置 eMMC（可选）

**全新安装会清除内置 eMMC 上的原系统和全部用户数据。** 先用上述 SSD 启动 LineageOS 并完成首次设置。安装器会复制当前 USB 系统，包括它的 Magisk 启动镜像。希望内置盘使用发布包自带的 Magisk 时，先完成 eMMC 安装，再更新 Magisk。

### 连接 ADB

在 Chromebook 上打开「设置 → 关于平板电脑」，连续点按「版本号」启用开发者选项。保持电脑与 Chromebook 接入同一网络，在「设置 → 系统 → 开发者选项」打开「无线调试」，用配对码配对。配对弹窗中的端口和无线调试主页面中的连接端口分别用于下列两条命令。电脑需要 [Android Platform Tools](https://developer.android.com/tools/releases/platform-tools) 中的 ADB。

```sh
adb pair CHROMEBOOK_IP:PAIR_PORT
adb connect CHROMEBOOK_IP:ADB_PORT
adb devices -l
serial=CHROMEBOOK_IP:ADB_PORT
adb -s "$serial" shell '/debug_ramdisk/su -c "id -u"'
```

将地址和端口替换为设备实际显示的值。在 Chromebook 的 Magisk 弹窗中允许 Shell 获取超级用户权限。最后一条命令应输出 `0`。

### 全新安装

先预览，并确认源盘是运行中的 USB SSD，目标是内置 eMMC。

```sh
adb -s "$serial" shell '/debug_ramdisk/su -c "/system/bin/wormdingler-install-emmc --plan"'
```

确认后运行安装器，保持 SSD 和电源连接，直到出现 `Installation verified`。

```sh
adb -s "$serial" shell '/debug_ramdisk/su -c "/system/bin/wormdingler-install-emmc --install"'
```

关机并拔掉 USB SSD，再从内置盘开机。第一次启动会创建加密的 F2FS 数据分区并进入设置向导。

### 保留数据升级

此方式适用于内置盘已安装本移植，并且新旧版本的 Android 签名密钥、分区布局和加密配置相容的情况。先用新版 USB SSD 启动，预览应显示内置目标盘和保留的用户数据容量。

```sh
adb -s "$serial" shell '/debug_ramdisk/su -c "/system/bin/wormdingler-install-emmc --plan-upgrade"'
```

确认预览后执行升级。

```sh
adb -s "$serial" shell '/debug_ramdisk/su -c "/system/bin/wormdingler-install-emmc --upgrade"'
```

看到 `Upgrade verified` 后关机、拔掉 SSD，再从内置盘开机。如果升级中断，可以从同一外置系统重新运行升级。若预览显示内置盘还是原厂布局，按全新安装流程操作。

## 更新 Magisk

参见 [Magisk 使用说明](magisk-boot.md)。
