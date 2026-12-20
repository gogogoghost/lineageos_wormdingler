# 构建和签名

## 主机工具

已验证的构建主机为 Debian 13 x86-64。先安装官方构建手册所列的依赖，再为此设备安装下列工具。不同发行版的包名可能不同。Repo 启动器使用 Android 文档的安装方式。

```sh
sudo apt install git-lfs curl dpkg cpio zip unzip xz-utils openssl \
    vboot-utils cgpt u-boot-tools device-tree-compiler lz4 f2fs-tools \
    e2fsprogs kmod libelf-dev libssl-dev dwarves
```

参考 [LineageOS 构建说明](https://wiki.lineageos.org/devices/akita/build/)和 [Android Repo 安装说明](https://source.android.com/docs/setup/download/downloading)。

## 源码准备

按 [README](../README.md#构建) 同步固定清单。Android 基线来自 LineageOS 的 manifest 提交 `8f999e214b9134cad51f34ff78ac62cb9c1db8a1`，清单中的各项目均锁定提交。内核基线为 Android Common Kernel `android17-6.18` 的 `c63a12fac62dcb5fcc040d543e5afae8104dbd4f`。

`prepare.sh` 会检查被修改项目的基础提交，并在应用补丁前检查补丁能否干净应用。重复运行时会识别已应用的补丁。第三方输入的缓存默认位于 Android 树的 `.repo/wormdingler-downloads`，可用 `WORMDINGLER_DOWNLOAD_CACHE` 指定已有缓存。更新上游时应重新生成锁定清单、移植补丁并完成实机复测。

`build.sh` 使用同步所得的 Android 工具链构建内核、DTB、`user` 系统、目标文件以及封装工具。默认使用 8 路 Ninja 任务、2 路高内存任务。可通过 `LINEAGE_BUILD_JOBS`、`NINJA_HIGHMEM_NUM_JOBS`、`GOMEMLIMIT` 和 `GOGC` 调节并行和内存占用。首次构建无需先准备旧版镜像。

32 GB 主机上，如果 Soong 分析因内存不足被终止，可在空闲时重试，并用 `taskset` 限制构建进程可用的 CPU。例如在可用 CPU 包含 0–7 的主机上，在原构建命令前加 `LINEAGE_BUILD_JOBS=4 NINJA_HIGHMEM_NUM_JOBS=1 taskset -c 0-7`。

## 签名和封装

首次构建会在所指定的仓库外目录生成 Android APK 与 APEX 签名密钥。后续版本请沿用同一目录并妥善备份。签名映射保留 APK 共享签名关系，Magisk APK 保留上游签名。发布 ZIP 同时生成 `.sha256`、`.sig` 和 `release-public.pem`。[Android 发布签名说明](https://source.android.com/docs/core/ota/sign_builds)

Depthcharge 启动分区使用 Chromebook 开发者模式可接受的 vboot 密钥。默认使用发行版的 `/usr/share/vboot/devkeys`，可通过 `WORMDINGLER_BOOT_KEYS` 指定与默认开发信任链兼容的密钥目录。Android 发布签名和 ChromeOS 启动签名分别处理。

`package-release.sh` 用签名后的目标文件重建动态分区并给同一构建的启动 ramdisk 加入 Magisk。脚本同时构建官方 U-Boot v2025.01，将 U-Boot 放入 vboot KERN-A，并把标准 Android boot image 放入独立的 `android_boot` 分区。脚本保持数据加密设置，校验 DTB、内核及启动配置，再生成原始镜像和紧凑 ZIP。已有本次编译的目标文件时可以只重新执行签名封装。输出目录需使用新路径。

```sh
./scripts/package-release.sh "$android_root" \
  "$android_root/out/target/product/wormdingler/obj/PACKAGING/target_files_intermediates/lineage_wormdingler-target_files.zip" \
  "$HOME/wormdingler-repack" "$HOME/keys/lineage-wormdingler"
```

如果使用了自定义 `OUT_DIR`，单独重新封装时同时设置 `ANDROID_PRODUCT_OUT` 和 `ANDROID_HOST_OUT`。用另一套 Android 签名密钥构建的系统应选择全新安装路径。同一套密钥、分区布局和数据加密配置是保留数据升级的前提。

设备构建还会安装 wormdingler-boot-tool、wormdingler-extract-boot 和 wormdingler-merge-boot。它们用于在设备内部转换 KERN-A 与标准 Android boot image，方便用户使用 Magisk App 修补 ramdisk。转换工具使用 libfdt 直接处理 FIT，不依赖主机上的临时文件或手工拆分 KERN-A。
