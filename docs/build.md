# 构建和签名

## 主机工具

已验证的构建主机为 Debian 13 x86-64。为源码、构建产物和签名封装预留约 400 GB 空间，建议准备 64 GB RAM。先安装官方构建手册所列的依赖，再为此设备安装下列工具。不同发行版的包名可能不同。Repo 启动器使用 Android 文档的安装方式。

```sh
sudo apt install git-lfs curl dpkg cpio zip unzip xz-utils openssl \
    vboot-utils cgpt u-boot-tools device-tree-compiler lz4 f2fs-tools \
    e2fsprogs kmod libelf-dev libssl-dev dwarves
```

参考 [LineageOS 构建说明](https://wiki.lineageos.org/devices/akita/build/)和 [Android Repo 安装说明](https://source.android.com/docs/setup/download/downloading)。

## 同步源码并构建

从本项目根目录开始。Android 源码目录应位于其他 Repo 工作区之外。清单文件名固定为 `lineage-24.0-r9.xml`。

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
./scripts/build.sh "$android_root" "$HOME/wormdingler-release" "$HOME/keys/lineage-wormdingler"
```

Android 基线来自 LineageOS 的 manifest 提交 `8f999e214b9134cad51f34ff78ac62cb9c1db8a1`，清单中的各项目均锁定提交。内核基线为 Android Common Kernel `android17-6.18` 的 `c63a12fac62dcb5fcc040d543e5afae8104dbd4f`。

`prepare.sh` 会检查被修改项目的基础提交，并在应用补丁前检查补丁能否干净应用。重复运行时会识别已应用的补丁。本地工作树可以在固定基线后提交补丁，脚本会核对基线在提交历史中，并用反向应用检查确认移植补丁完整，再同步板级文件。第三方输入的缓存默认位于 Android 树的 `.repo/wormdingler-downloads`，可用 `WORMDINGLER_DOWNLOAD_CACHE` 指定已有缓存。更新上游时应重新生成锁定清单、移植补丁并完成实机复测。

`build.sh` 使用同步所得的 Android 工具链构建内核、DTB、`user` 系统、目标文件以及封装工具。默认使用 8 路 Ninja 任务、2 路高内存任务。可通过 `LINEAGE_BUILD_JOBS`、`NINJA_HIGHMEM_NUM_JOBS`、`GOMEMLIMIT` 和 `GOGC` 调节并行和内存占用。首次构建无需先准备旧版镜像。

32 GB 主机上，如果 Soong 分析因内存不足被终止，可在空闲时重试，并用 `taskset` 限制构建进程可用的 CPU。例如在可用 CPU 包含 0–7 的主机上，在原构建命令前加 `LINEAGE_BUILD_JOBS=4 NINJA_HIGHMEM_NUM_JOBS=1 taskset -c 0-7`。

小改动触发大范围编译时，可查 `out/siso_explain`。若记录显示现有对象文件比主机工具、生成头文件或接口产物旧，构建器会重建依赖这些文件的目标。继续用同一个输出目录跑完标准构建，再从本次生成的 `target-files-package` 签名封装。

## 签名和封装

首次构建会在所指定的仓库外目录生成 Android APK 与 APEX 签名密钥。后续版本请沿用同一目录并妥善备份。签名映射保留 APK 共享签名关系，Magisk APK 保留上游签名。发布 ZIP 同时生成 `.sha256`、`.sig` 和 `release-public.pem`。[Android 发布签名说明](https://source.android.com/docs/core/ota/sign_builds)

Depthcharge 启动分区使用 Chromebook 开发者模式可接受的 vboot 密钥。默认使用发行版的 `/usr/share/vboot/devkeys`，可通过 `WORMDINGLER_BOOT_KEYS` 指定与默认开发信任链兼容的密钥目录。Android 发布签名和 ChromeOS 启动签名分别处理。

`package-release.sh` 用签名后的目标文件重建动态分区并给同一构建的启动 ramdisk 加入 Magisk。脚本同时构建官方 U-Boot v2025.01，将 U-Boot 放入 vboot KERN-A，并把标准 Android boot image 放入独立的 `android_boot` 分区。脚本保持数据加密设置，校验 DTB、内核及启动配置，再生成原始镜像和紧凑 ZIP。已有本次编译的目标文件时可以只重新执行签名封装。输出目录需使用新路径。

U-Boot 默认在临时工作树从 `v2025.01` 应用仓库里的补丁和 `u-boot.env`。本机 U-Boot 源码目录用作 Git 缓存，默认封装不会使用其中未提交的调整。`WORMDINGLER_UBOOT_SOURCE` 用于明确指定开发工作树。若开发工作树仍带有旧版 SC7180 GCC 补丁，从干净的 `v2025.01` 工作树重建。更新 U-Boot 时核对 SC7180 时钟及复位表、QMP USB3 PHY、Realtek Hub、内存和蓝牙设备树交接，并复测 USB、eMMC 和 Fastboot。

```sh
./scripts/package-release.sh "$android_root" \
  "$android_root/out/target/product/wormdingler/obj/PACKAGING/target_files_intermediates/lineage_wormdingler-target_files.zip" \
  "$HOME/wormdingler-repack" "$HOME/keys/lineage-wormdingler"
```

如果使用了自定义 `OUT_DIR`，单独重新封装时同时设置 `ANDROID_PRODUCT_OUT` 和 `ANDROID_HOST_OUT`。用另一套 Android 签名密钥构建的系统应选择全新安装路径。同一套密钥、分区布局和数据加密配置是保留数据升级的前提。

封装开始时会运行 `scripts/validate-target-files.py`。它逐项比较目标文件 ZIP 和同一次构建的产品目录，覆盖内核、DTB、内核模块、Audio APEX、Venus 固件（并核对 `vendor/dependencies.json` 的固定 SHA-256）、图形驱动、Codec2 库、必需的 vendor/system HAL 与工具二进制，以及 SELinux 策略与 Codec2 扩展 seccomp 策略。内核模块同时核对完整文件名单和每个文件的哈希。仅重新签名时也需要保留对应的产品目录。随后 `pack-usb-image.py` 从最终 vendor EROFS 读取实际 SELinux 标签，反编译 `precompiled_sepolicy` 核对热区标签和 HAL 读取权限，并核对 system、system_ext 和 product 的策略摘要。

目标文件中的 `BOOT/cmdline` 和封装前最终 `boot.img` 头部都要与 `kernel-cmdline.txt` 一致。Linux 发布配置使用 `loglevel=4`，保留串口错误和内核环形缓冲区。出现参数不一致时重新生成 `target-files-package`，以便用同一构建重新签名。

扬声器连续输出需要同一构建的 Audio APEX、vendor/build.prop 和 vendor_property_contexts。封装会解开最终 vendor 分区里的 Audio APEX，检查服务二进制是否包含对应实现。修改 PRODUCT_PACKAGES、PRODUCT_COPY_FILES、设备端程序或 SELinux 配置后，重新运行 target-files-package。

音频的四处源码一起验收。`patches/external-tinyalsa_new.patch` 按 ALSA 协商的周期和缓冲区大小分配 PCM 映射，`patches/hardware-interfaces.patch` 保留扬声器连续输出，`patches/kernel-google-wormdingler.patch` 中的 `sound/soc/qcom/lpass-cpu.c`、`lpass-platform.c` 与 `lpass.h` 修复 LPASS 音频传输，`device.mk` 选择 speaker device 1 和两个 period。

当前内核补丁保留以下针对 SKU 1024 实机问题的硬件规避：

- `drivers/mmc/host/cqhci-core.c`：对 `MMC128` eMMC 的 CQE 读操作全程使用一致 DMA 缓冲（不再在启动 30 秒后关闭），避免运行期 streaming DMA 读损坏导致 EROFS/F2FS 异常。
- `drivers/platform/chrome/cros_ec.c`：设置 `EC_HOST_SLEEP_TIMEOUT_INFINITE`，避免 EC 在休眠时误报 host sleep timeout。
- `drivers/clk/qcom/gcc-sc7180.c`：为 `gcc_camera_hf_axi_clk` 设置 `BRANCH_HALT_SKIP`，保证相机时钟探测可用。

SC7180 Venus 固件固定为 `VIDEO.VE.5.4-00058-PROD-4`。准备脚本按固定版本准备固件，打包时核对镜像内固件的 SHA-256。arm64 的 libc `poll()` 使用 `ppoll(2)`，封装检查基础 seccomp 策略中的 `ppoll` 条目。发布前用至少十秒的样本验证 H.264、HEVC、VP8 和 VP9 的 Surface 硬解。按时间戳将硬解画面的 YUV 采样值与软件解码参考对照，并检查连续播放、跳转、帧数和内核报错。

相机 HAL 启动前，`wormdingler-camera-labels` 会修复仍带通用标签的 V4L2 子设备。保留 `ueventd.wormdingler.rc` 和修复服务使用同一个 `cameraserver` 用户。发布前冷启动多次，检查所有 `/dev/v4l-subdev*` 的 SELinux 标签为 `video_device`，并在前后摄像头上分别验证预览和 JPEG 拍照。

Android 工作树位于独立的目录中。修改移植仓库中的板级文件后，运行 `./scripts/prepare.sh --sync-board-files "$android_root"` 同步板级文件，再运行 `build.sh`。只执行 `prepare.sh` 时会报告已有文件差异。`package-release.sh` 在封装前也会比较两个工作树中的板级文件。

离线核对发布产物可在输出目录执行以下命令。

```sh
name=lineage-24.0-wormdingler-usb-user-signed
sha256sum -c "$name.img.sha256" "$name.zip.sha256"
openssl dgst -sha256 -verify release-public.pem -signature "$name.zip.sig" "$name.zip"
unzip -t "$name.zip"
```

设备构建还会安装 wormdingler-boot-tool、wormdingler-extract-boot 和 wormdingler-merge-boot。它们用于在设备内部转换 KERN-A 与标准 Android boot image，方便用户使用 Magisk App 修补 ramdisk。转换工具使用 libfdt 直接处理 FIT，不依赖主机上的临时文件或手工拆分 KERN-A。

发布时会在 target-files 和成品 `vendor` 镜像里分别核对 `init.wormdingler.rc` 与板级源码。成品还必须包含把 `/dev/block/by-name/boot` 指向 `android_boot` 的规则，Magisk 直接安装依靠这条别名选择第二阶段。

发布前按[安装指南](install.md)使用签名 ZIP 从 USB 和 eMMC 分别完成全新安装。检查两次启动的 KERN-A PARTUUID、`/metadata` 来源、Magisk 的 `boot` 别名和三项发布分区摘要，并复测 [README 所列硬件功能](../README.md#实机状态)。
