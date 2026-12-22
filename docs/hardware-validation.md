# 硬件回归检查

发布验收先用全量签名 ZIP 干净写入外置 SSD，完成一次 USB 冷启动及 ADB 回归，再用同一版写入 eMMC，手动切换内置启动并重复 ADB 回归。每次用发布构建采集从上电到内核交接的 AP 串口，记录 `KERN-A`、`android_boot` 和 `super` 的读回摘要。测试阶段保持当前启动状态，切换介质由操作者手动进行。

    serial=DEVICE_IP:ADB_PORT
    adb connect "$serial"
    adb -s "$serial" shell getprop ro.boot.verifiedbootstate
    adb -s "$serial" shell getprop ro.boot.boot_part_uuid
    adb -s "$serial" shell 'cat /proc/sys/kernel/random/boot_id; grep " /metadata " /proc/mounts'
    adb -s "$serial" shell getprop ro.boot.uboot_timing_ms
    adb -s "$serial" shell readlink -f /dev/block/by-name/boot
    adb -s "$serial" shell getenforce

将 `ro.boot.boot_part_uuid` 与本次写盘后的 KERN-A PARTUUID 核对。外置启动的耗时字段以 `usb,` 开头，`/metadata` 和 `boot` 应分别来自外置盘的第 4 和第 2 分区。内置启动时字段以 `mmc,` 开头，两个路径分别为 `/dev/block/mmcblk1p4` 和 `/dev/block/mmcblk1p2`。内置启动验证时可保留外置 SSD，以检查两个可用系统同时存在时仍然选中内置盘。

图形栈应报告 freedreno、FD618 和 OpenGL ES 3.2。Vulkan 复测使用 Turnip Adreno 618，检查 API 版本和 GPU buffer 传输。硬件解码使用 MediaCodec 显式选中 c2.v4l2.avc.decoder、c2.v4l2.hevc.decoder、c2.v4l2.vp8.decoder 和 c2.v4l2.vp9.decoder，通过 Surface 接收并统计输出帧。VP9 另测 1080p 播放和跳转，记录解码前后的 boot ID 并检查 Venus 固件错误。

音频检查覆盖 CARD_0_DEV_1 扬声器播放和 CARD_0_DEV_0 麦克风录音。用正常媒体音量播放，并由设备旁的人确认实际有声。播放帧数和录音采样用于定位软件路径。若内核出现 SID=0x1021、MultiMedia1: bus access error 或 LPASS SMMU fault，保留 dmesg 和 AudioFlinger 日志。

设备功能回归还应检查前后摄像头、触屏、磁吸键盘和触控板、USB host、加速度计与陀螺仪、Wi-Fi 连接、蓝牙 HCI、存储读写、电池温度和 Thermal HAL。缺少实体振动器的 SKU 不应把无 vibrator 节点判为构建失败。

R9 的完整验收记录见 [R9 实机验收](r9.md)。发布前先运行 scripts/validate-target-files.py，再运行 scripts/package-release.sh。镜像生成后使用 .img.sha256、.zip.sha256 和 .zip.sig 完成校验。

## 2026-12-21 两阶段启动回归

- r7 从 USB 完成启动，Thermal HAL 上报 CPU、GPU 和电池温度。前后摄各取得 5 帧，Vulkan GPU 搬运匹配 1024/1024 个值。设备端确认系统声音可听，麦克风采样 16,000 帧。确认声音之前曾临时挂载 R9 的 tinyalsa 并重启音频 HAL。
- 用 Surface 测试时，r7 的 H.264、HEVC、1080p VP9 分别输出 11/12、12/12、115/120 帧。VP9 测试后，`00064-PROD-1` 固件报错，旧 Venus 模块在恢复路径发生空指针异常。构建时按 [签名和封装](build.md#签名和封装) 核对固件和整套内核模块、Codec2 产物。
- SuzyQable 的 Cr50 日志在 AP 上电后约 31 秒报告 AP UART 开启。用 [两阶段启动链](two-stage-boot.md#u-boot-内存布局) 中的 ADB 命令收集 U-Boot 各步耗时。
- r8 从 USB 完成启动。U-Boot 读回的 USB 初始化、GPT 定位、头部读取和镜像读取分别为 6,031、76、8、170 毫秒。用 Cr50 的 AP 事件和 Linux uptime 估算，上电到 Linux 开始约 28.3 秒，AP UART 在约 31.7 秒开启。约 22 秒仍需细分 ChromeOS 固件、U-Boot 初始化和 Linux 交接。
- r8 的 Surface 硬解复测通过 H.264 12/12、HEVC 12/12、VP8 50/50 和 1080p VP9 120/120 帧。VP9 跳转后通过 60/60 帧。测试前后 boot ID 一致。蓝牙 HCI 固件加载完成，但管理接口的已配置控制器列表为空，传给 Linux 的设备树缺少 `bluetooth0` 的 `local-bd-address`。
- 两阶段 r9 从 USB 手动启动完成，`/metadata` 挂载自 `/dev/block/sda4`。Linux 收到 `bluetooth0` 的有效地址，Android 蓝牙状态为 `ON`，设备端确认能扫描到附近设备。r9 的 Android 第二阶段及系统分区沿用已实测的 r8 内容。

### 两阶段 r9 启动实测

| 区间 | 耗时 |
| --- | ---: |
| AP 上电到 U-Boot `board_init_f`（估算，包含 ChromeOS 固件） | 6.81 秒 |
| U-Boot `board_init_f` 到 `main_loop` | 14.38 秒 |
| 其中两次驱动模型初始化 `dm_f` 和 `dm_r` | 6.23 + 6.07 秒 |
| U-Boot `main_loop` 到 `bootm_start` | 6.32 秒 |
| 其中 USB 初始化、GPT 定位、头部及镜像读取 | 6,031 / 77 / 8 / 169 毫秒 |
| U-Boot `bootm_start` 到 `start_kernel` | 0.124 秒 |
| AP 上电到 Linux 启动（Cr50 与 Linux uptime 对齐估算） | 27.63 秒 |
| AP 上电到 Cr50 开启 AP UART | 31.98 秒 |
| Linux 启动到 Android 结束开机动画（`wm_boot_animation_done`） | 36.29 秒 |

本次为开启 U-Boot 详细日志的构建，U-Boot 实测共 20.83 秒。Android 结束开机动画约在 AP 上电后 63.9 秒。`dm_f` 和 `dm_r` 包含设备绑定和初始化时的日志输出耗时。

### 两阶段 r10 启动实测

r10 使用 U-Boot 发布日志级别 4，保留串口和设备树中的完整 Bootstage。封装后对照 r9 原始镜像核验 KERN-A 外的区域逐字节一致。相同 USB SSD 上读取的 Bootstage、Cr50 日志和 Android 事件结果如下。

| 区间 | r9 | r10 |
| --- | ---: | ---: |
| AP 上电到 Linux 启动（估算） | 27.63 秒 | 9.05 秒 |
| U-Boot `board_init_f` 到 `start_kernel` | 20.83 秒 | 3.82 秒 |
| 其中两次驱动模型初始化 | 12.30 秒 | 0.59 秒 |
| 其中 USB 初始化 | 6.031 秒 | 2.065 秒 |
| 其中 GPT、头部及镜像读取 | 77 / 8 / 169 毫秒 | 45 / 9 / 170 毫秒 |
| AP 上电到 Cr50 开启 AP UART | 31.98 秒 | 13.43 秒 |
| Linux 启动到 Android 结束开机动画 | 36.29 秒 | 38.14 秒 |
| AP 上电到 Android 结束开机动画（估算） | 63.92 秒 | 47.19 秒 |

r10 启动后仍挂载 USB 的 `/dev/block/sda4`，Linux 设备树里的蓝牙地址有效，Android 蓝牙状态为 `ON`。`android_boot` 里的 `loglevel=7` 来自旧 Android 构建，板级源码已为 `loglevel=4`。这次从 Linux 启动到开机动画结束，SuzyQable 记录了约 215 KiB 串口日志。后续封装检查 `BOOT/cmdline` 和最终 `boot.img` 头部，避免沿用详细日志参数。

### 两阶段 r11 启动实测

同一块 USB SSD 上，快速扫描使 USB 初始化从 2,065 毫秒降到 1,346 毫秒。GPT 定位、头部读取和镜像读取分别为 45、9、169 毫秒。U-Boot 从 3.82 秒降到 3.09 秒，上电到 Linux 从约 9.05 秒降到 8.33 秒，Linux 启动后 37.11 秒结束开机动画。该次使用原 Android 第二阶段。

SELinux 为 enforcing，蓝牙状态为 `ON`，GPU 报告 FD618，前后两颗相机均已枚举，音频声卡和硬件 Codec2 服务已注册。内核启动日志未见 panic、存储 I/O 错误或 Venus 固件崩溃。快速 USB 扫描失败后的完整重扫已用 U-Boot 沙箱覆盖。

随后使用全量写盘脚本更新同一块 1 TB SSD。全量包使用已实测的 r11 KERN-A，Android boot 头的 `loglevel` 改为 4，内核、DTB、Magisk ramdisk 和系统分区沿用已验收产物。主机逐字节读回 KERN-A、android_boot、metadata 和 super，确认 misc 已清空、F2FS 的两份超级块均与 928.24 GiB 的 userdata 分区一致。

全量 r11 随后从 USB 启动完成，内核串口级别为 4。扬声器播放 96,000 帧并通过麦克风回录确认，前后摄像头各交付 5 帧 640×480 图像，GPU 枚举为 FD618 / Turnip。Surface 硬解输出 H.264 24/24、HEVC 24/24、VP8 50/50、1080p VP9 120/120 帧，VP9 跳转后 60/60 帧。

加速度计和陀螺仪在内核 IIO 下均可见，但 Android 的 `dumpsys sensorservice` 报告无传感器。运行中的预编译策略只标记了 `cros-ec-sensorhub.1.auto`，本次内核枚举为 `.2.auto`。应同时在 `vendor_sepolicy.cil` 和最终 `precompiled_sepolicy` 中核对通用的 `cros-ec-sensorhub.` 规则。eMMC 的保留数据升级预检通过，传感器修复在 USB 上通过实机验收后再写入。

### r12 传感器修复

r12 使用当前设备源码生成的两份策略产物重新签名。反编译结果确认二进制策略只调整 EC Sensor Hub 标签，保留 SELinux enforcing 和已有权限。封装分别检查 target-files 中的 vendor CIL 和最终 vendor 镜像中的预编译策略。

同一块 USB SSD 从 r11 保留数据升级到 r12。主机读回 KERN-A、android_boot 和 super，三个分区的 SHA-256 均与签名发布镜像一致。主、备 GPT、misc、metadata 及 userdata 首尾各 4 MiB 的摘要与写入前一致。

r12 手动从 USB 完成启动，SELinux 为 enforcing。IIO 节点使用 `wormdingler_ec_sensors` 标签，`dumpsys sensorservice` 枚举加速度计和陀螺仪，普通应用从两者各收到 8 个时间戳递增的三轴样本。U-Boot 记录 USB 初始化、GPT 定位、头部读取和镜像读取分别为 1,365、1、8、169 毫秒。

r12 同次启动中，内置扬声器播放 96,000 帧，麦克风回录中的 913 Hz 分量高于静音基线。前后摄像头各交付 5 帧 640×480 图像。OpenGL ES 3.2 使用 freedreno FD618，Vulkan 使用 Turnip Adreno 618。Surface 硬解输出 H.264 24/24、HEVC 24/24、VP8 50/50、1080p VP9 120/120 帧，VP9 跳转后 60/60 帧。Wi-Fi 已连接，蓝牙为 `ON`，Thermal HAL 正常上报温度，内核未记录 panic、存储 I/O 错误或 Venus 固件崩溃。

USB 验收通过后，使用 `wormdingler-install-emmc --upgrade` 从运行中的 USB 系统将 r12 写入内置 eMMC `/dev/block/mmcblk1`。安装器的直接读回校验通过，另从 eMMC 独立读取 KERN-A、android_boot 和 super，SHA-256 均与签名镜像相同。写入前后的主、备 GPT、misc、metadata 及 userdata 首尾各 4 MiB 摘要相同。

随后手动关机并尝试从内置 eMMC 启动，设备黑屏。Cr50 记录 AP 上电，本次启动没有捕获到 AP UART 输出，ADB 未上线。内置启动尚未通过验收。

替换为带启动盘 UUID 校验的诊断版 KERN-A 后，SuzyQable 捕获到 U-Boot 匹配内置 KERN-A、从 `mmc 1` 读取 `android_boot` 的头部和全部 102,240 个所需扇区，并交接给 Linux。Linux 随后访问 `/dev/block/mmcblk1p6`。外置 SSD 仍使用 r12 的 KERN-A，外置路径的新版实机验收待完成。

## 2026-12-22 全新 USB 启动回归

r14 全量写入外置 SSD 后自动复位。诊断版的 AP 串口显示 U-Boot 匹配 USB 的 KERN-A，成功读取 `android_boot` 的 102,240 个扇区。`Starting kernel ...` 后，U-Boot 在清理 eMMC 设备时触发 SError `0xbe000011`。用诊断构建的 ELF 解析异常地址，定位到 SDCC1 的 `sdhci_set_clock()`。SC7180 的 USB2 PHY 复位偏移已按 Linux GCC 表修正。发布构建从此也初始化早期 AP UART，日志级别维持 4。

r15 从 r14 已签名镜像更新 KERN-A 并重签紧凑包，逐项校验 Android 分区内容与 r14 一致。使用紧凑包干净写入同一块 1 TB SSD 后，KERN-A、`android_boot`、`metadata` 和 `super` 的 SHA-256 均与发布包一致，两份 F2FS 超级块均符合新 `userdata` 容量。AP 串口在 Linux 交接前已开启，记录 U-Boot 从 `board_init_f` 到 `start_kernel` 用时 3.70 秒，eMMC 探测 543 毫秒、USB 初始化 1,345 毫秒、GPT 定位 1 毫秒、头部及镜像读取 8 和 170 毫秒。随后出现 Linux 启动日志，操作者确认 Android 正常启动。

r15 USB ADB 回归确认 SELinux enforcing、加密 F2FS、8 MiB 文件写入及摘要读回、Magisk 正确定位 `/dev/block/sda2`。FD618 的 OpenGL 像素读回和 Turnip 的 Vulkan 1024/1024 个值传输均通过。Surface 硬解交付 H.264 12/12、HEVC 12/12、VP8 50/50、1080p VP9 120/120 帧，VP9 跳转后 60/60 帧。扬声器播放完 96,000 帧且麦克风回录检测到 913 Hz，前后摄像头均交付预览帧和 1280×720 JPEG。加速度计、陀螺仪分别收到 12 个样本，BLE 收到 140 条报告，Wi-Fi 和 USB host 工作正常。

从 USB 执行 `wormdingler-install-emmc --install` 完成全新安装，直接 I/O 校验通过，独立核对主备 GPT、KERN-A、`super` 和清空的 userdata 头部。安装前操作者在 USB 上直接更新过 Magisk，安装器读回与该 USB 分区一致。为验收原版 r15，将发布包中的 `android_boot` 写入 eMMC 并单独校验摘要。首次内置启动匹配新建的 KERN-A UUID，读取 `mmc1` 上的第二阶段，U-Boot 从 `board_init_f` 到 `start_kernel` 用时 2.82 秒。Linux 启动后检测到空白的内置 userdata 并启动 F2FS 格式化。

内置首启完成设置，ADB 确认 `/metadata` 挂载自 `mmcblk1p4`，加密 F2FS 数据映射自 `mmcblk1p6`，8 MiB 读写校验通过。Magisk 定位 `/dev/block/mmcblk1p2`，KERN-A、`android_boot` 和 `super` 的摘要均匹配发布包。OpenGL、Vulkan、四种 Surface 硬件解码及 VP9 跳转复测与 USB 结果一致。扬声器和麦克风回录通过，前后摄像头均交付预览和 JPEG，加速度计、陀螺仪各收到 12 个样本，BLE 扫描收到 185 条报告。操作者确认实体输入检查通过，ADB 记录到磁吸键盘、触控板和触控笔输入。两次硬件回归均未出现 panic、存储 I/O 错误或 Venus 固件崩溃。

内置系统用 EC RTC 做了 58 秒定时唤醒测试。内核在该时段完成两次深度休眠并有一次中止，报告唤醒源为 `chromeos-ec`。短按电源键后屏幕和无线 ADB 恢复，前后 boot ID 一致。检查时 USB-C 连接 SuzyQable，电池读取正常并报告放电，USB-C PD 充电及外接显示需使用相应外设单独验收。
