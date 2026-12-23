# Lenovo Chromebook Duet 3 的 LineageOS

这是 Lenovo Chromebook Duet 3（`wormdingler`）的 LineageOS 24.0 / Android 17 移植。实机验收使用 SC7180、4 GB 内存、BOE 面板的 **SKU 1024**。系统可从外置 USB SSD 运行，也可安装到内置 eMMC。

## 下载

从 [最新发布页](https://github.com/gogogoghost/lineageos_wormdingler/releases/latest)下载约 1 GB 的 `lineage-24.0-wormdingler-usb-user-signed.zip` 和同名的 `.zip.sha256`，保存在同一目录。发布页也提供 `.zip.sig` 和 `release-public.pem`，用于验证签名。

## 实机状态

| 功能 | 验收结果 |
| --- | --- |
| 启动与存储 | USB SSD 和内置 eMMC 均完成全新安装、保留数据原地升级、首次启动和加密 F2FS 读写 |
| 屏幕与输入 | 内置屏幕、触屏、磁吸键盘、触控板和触控笔 |
| 音频 | 内置扬声器播放、内置麦克风录音 |
| 摄像头 | 前后摄像头均正常枚举（冷启动下全部 `/dev/v4l-subdev*` 均为 `video_device`），可正常预览和 JPEG 拍照 |
| GPU | Adreno 618 的 OpenGL ES 3.2 渲染及 Vulkan 数据传输 |
| 视频硬解 | H.264、HEVC、VP8、VP9 硬解均使用 V4L2 MMAP 输入并修复输出裁剪，多分辨率及并发抽样比对均零偏差 |
| 连接与传感器 | Wi-Fi 联网、蓝牙 LE 扫描、USB 主机模式、加速度计、陀螺仪 |
| 电源 | 电池和温度读数、内置系统深度休眠后按电源键唤醒 |

USB-C PD 充电和 USB-C 外接显示尚待实测。

## 安装

1. 按[安装指南](docs/install.md)在 Linux 电脑上把 ZIP 写入 USB SSD。
2. 从 Chromebook 的开发者模式菜单选择外置磁盘，完成 Android 首次设置。可以继续从 USB 使用系统。
3. 如果希望从内置盘运行，按指南通过 ADB 安装到 eMMC。全新安装会清除内置盘上的原系统和数据。

系统自带 Magisk。更新方法见 [Magisk 使用说明](docs/magisk-boot.md)。

## 从源码构建

自编译、签名和重新封装见[构建指南](docs/build.md)。板级维护参考[两阶段启动链](docs/two-stage-boot.md)及[源码和第三方组件](docs/sources.md)。
