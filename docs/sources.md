# 源码和第三方组件

| 组件 | 来源 |
| --- | --- |
| Android 平台 | [LineageOS 24.0](https://github.com/LineageOS/android)，使用锁定清单中的提交 |
| 内核 | [Android Common Kernel android17-6.18](https://android.googlesource.com/kernel/common/+/refs/heads/android17-6.18)，以 `c63a12fac62dcb5fcc040d543e5afae8104dbd4f` 为基线 |
| SC7180 摄像头、GPU 和板级配置参考 | [postmarketOS v26.06](https://gitlab.postmarketos.org/postmarketOS/pmaports/-/tree/v26.06)，以及 [Trogdor LineageOS 社区移植](https://github.com/YAJATapps/android_device_google_trogdor/tree/lineage-24-v7) |
| libcamera CAMSS 和 SoftISP | 基于 [AOSP libcamera](https://android.googlesource.com/platform/external/libcamera)，移植 [Trogdor Android libcamera](https://github.com/YAJATapps/android_external_libcamera) 的板级改动 |
| Qualcomm 固件及 Mesa Freedreno / Turnip | [Trogdor 的板级文件](https://github.com/YAJATapps/android_vendor_google_trogdor/tree/14de8d54f8c91c4831954a4a7816aeb64bd13ea1)，下载所需文件后逐项校验 |
| 无线监管数据库和上游签名 | Debian 的 `wireless-regdb` 2026.09.03，版权文件随原包提取 |
| Magisk | [官方 Magisk v31.1 APK](https://github.com/topjohnwu/Magisk/releases/tag/v31.1)，用于启动封装和安装用户应用 |
| 首屏图形 | [Google G 图形](https://www.google.com/images/branding/googleg/1x/googleg_standard_color_128dp.png)，转换为 128×128 的内核启动图 |

原有代码和固件遵循各自来源中的版权和许可证。新增构建脚本采用 Apache-2.0。内核改动按内核对应源码的许可分发。固件、Mesa 二进制和 Magisk APK 由构建脚本获取，适用上游分发条款。第三方商标及图形的权利归原所有者。
