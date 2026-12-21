# LineageOS for Lenovo Chromebook Duet 3 (wormdingler)

基于官方 LineageOS 24.0 / Android 17 的 Lenovo Chromebook Duet 3 移植。目标为 SC7180、4 GB 内存、BOE 面板的 **SKU 1024**。系统采用标准平板配置，启用分屏、自由窗口、SELinux enforcing 和文件级加密。只读系统分区使用 EROFS + LZ4，数据分区使用 F2FS。启动链采用 vboot KERN-A 中的 U-Boot 第一阶段和独立 `android_boot` 第二阶段，详见[两阶段启动链](docs/two-stage-boot.md)。

R9 已在 USB SSD 和内置 eMMC 上完成启动验证。实测包括前后摄像头、扬声器和麦克风、触屏和磁吸键盘触控板、传感器、Wi-Fi、蓝牙、OpenGL ES、Vulkan、H.264 / HEVC / VP9 硬解和深睡唤醒。eMMC 保留数据升级与 CQE 已实机确认。硬件回归和发布前检查见 [硬件回归检查](docs/hardware-validation.md)，完整 R9 结果见 [R9 验收记录](docs/r9.md)。

## 构建

准备 x86-64 Linux 主机。为源码、构建中间产物和签名封装预留约 400 GB 空间。建议准备 64 GB RAM。内存较少时可用 swap，并按构建文档限制并发。安装 Android/LineageOS 的构建依赖和本项目的镜像工具，详见 [构建文档](docs/build.md#主机工具)。

以下命令从移植仓库根目录执行。根据磁盘空间调整 Android 源码目录，并选择未嵌套在其他 Repo 工作区中的路径。

```sh
source_repo=$(pwd -P)
android_root="$HOME/android/wormdingler"
mkdir -p "$android_root"
cd "$android_root"
repo init -u "$source_repo" -b main -m manifests/lineage-24.0-r9.xml \
    --git-lfs --no-clone-bundle --depth=1
repo sync -c -j4 --fail-fast
cd "$source_repo"
./scripts/prepare.sh "$android_root"
./scripts/build.sh "$android_root" "$HOME/wormdingler-r9" "$HOME/keys/lineage-wormdingler"
```

`repo init` 从移植仓库获取锁定清单，Android 项目直接从 LineageOS 和 AOSP 同步。`prepare.sh` 获取固定的 Android Common Kernel 提交，应用补丁并校验第三方构建输入。`build.sh` 构建 `lineage_wormdingler-cp2a-user`，生成并保留本地签名密钥，封装已签名的紧凑 ZIP、SHA-256 和分离签名。[构建和签名说明](docs/build.md)

## 启动与安装

在 Linux 主机上用 `wormdingler-disk.py` 将紧凑 ZIP 直接写入 USB SSD。进入 Duet 3 的开发者模式启动菜单，选择外部存储。在 USB 系统完成初始化后，可通过 ADB 和 Magisk 授权运行内置 eMMC 安装器。`--install` 初始化整个 eMMC，`--upgrade` 用于兼容旧版的保留数据升级。[写盘与升级步骤](docs/install.md)

设备内置 wormdingler-extract-boot 和 wormdingler-merge-boot，可以把特殊的 KERN-A 转换成 Magisk App 能处理的标准 Android boot image，再合并回已签名的 KERN-A。完整步骤见 [Magisk 启动镜像修补](docs/magisk-boot.md)。

## 源码

- [设备配置](device/google/wormdingler)包含板级 HAL、SELinux 策略、内核配置、写盘工具和 eMMC 安装器。
- [锁定清单](manifests/lineage-24.0-r9.xml)和[补丁索引](patches/series.tsv)记录 Android 源码和内核基线。
- [依赖清单](vendor/dependencies.json)记录板级固件、Mesa、无线监管数据库和 Magisk 的来源及 SHA-256。[来源及许可证](docs/sources.md)
