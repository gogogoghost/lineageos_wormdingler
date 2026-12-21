# 两阶段启动链

Duet 3 的 ChromeOS 开发者模式仍然从 vboot `KERN-A` 启动。`KERN-A` 现在只承载带 Wormdingler DTB 的 U-Boot 第一阶段，U-Boot 再按固定优先级读取名为 `android_boot` 的 Android boot image，并执行标准 Android 第二阶段。

USB 启动时，U-Boot 先扫描 USB SCSI 磁盘上的 `android_boot`，找不到时再检查 eMMC。同一分区布局可以用于 eMMC，布局顺序为 `KERN-A`、`android_boot`、`misc`、`metadata`、`super`、`userdata`。

自动启动的第一次 USB 扫描保留各 Hub 的电源稳定时间，随后最多等待 300 毫秒判断端口连接。如果第一次扫描未能启动 Android，U-Boot 会用默认 1,000 毫秒的连接等待重扫 USB，再尝试 eMMC。手动 `usb start` 与 Fastboot 使用默认连接等待。串口分别记录第一次扫描和完整重扫的时间。

这让 Magisk 只需要修补标准 Android boot image。更新 Magisk 时不需要重新签署或重建 `KERN-A`，也不会改动 U-Boot 第一阶段。设备内的提取和合并脚本默认操作 `/dev/block/by-name/android_boot`，输出文件仍需人工复核后写回该分区。

构建脚本基于 U-Boot v2025.01。打包脚本为 `u-boot-dtb.bin` 添加 ARM64 Image 头和入口跳板，再与板级 DTB 一起装入 FIT，最后生成 vboot 签名的 `KERN-A`。Depthcharge 从 FIT 选择对应机型的配置，再进入 U-Boot。

## U-Boot 内存布局

U-Boot 将 `android_boot` 读入 `0xA0000000`，并通过 `kernel_addr_r=0x88000000` 将 Android 内核放到源镜像之外，并把 KERN-A 的 PARTUUID 注入 Android 命令行，确保 Android init 能定位启动磁盘。这样 `bootm` 在提取 ramdisk 和 DTB 前不会覆盖 Android boot image 的后续内容。

U-Boot 先读取 `android_boot` 的前 4 KiB，再把 `abootimg get size` 返回的字节数向上取整为 512 字节扇区。`setexpr` 按十六进制解析操作数，因此计算使用 `+ 0x1ff` 和 `/ 0x200`。USB 和 eMMC 共用这段计算。算出的扇区数必须在分区范围内，无法解析镜像长度时回退到读取整个分区。

发布构建默认使用 U-Boot 日志级别 4。给构建脚本或发布脚本设置 `WORMDINGLER_UBOOT_DEBUG=1` 可启用早期 UART 提示和日志级别 7。使用 SuzyQable 时，可在 Cr50 串口通过 `ccdstate` 检查 AP UART 是否开启。

U-Boot 在串口为 USB 或 eMMC 初始化、GPT 定位、读取头部及计算大小、读取镜像分别输出 `time`。发布和调试构建都会在交给 Linux 前打印 Bootstage 的微秒报告，包含 U-Boot 自身初始化和 `bootm` 阶段。ChromeOS 固件选择启动盘和 Android 首次启动的耗时在这份报告之外。

如果 AP UART 在 U-Boot 交接之后才开启，从启动后的 `adb shell getprop ro.boot.uboot_timing_ms` 读取存储记录。字段依次是启动介质、存储初始化、GPT 定位、头部读取和镜像读取，四个时间字段以毫秒为单位。

完整报告也会写入 Linux 设备树的 `/sys/firmware/devicetree/base/bootstage`。其中 `mark` 和 `accum` 是大端 32 位微秒值。用 `board_init_f` 到 `start_kernel` 的差值量出 U-Boot 第一阶段，并与 Cr50 的 AP 上电事件及 Linux uptime 对照。实测启动速度时使用默认的日志级别 4，避免大量串口调试输出影响计时。

Magisk 已授权 ADB 时，可以在主机保存并查看完整报告。

```sh
adb -s "$serial" exec-out '/debug_ramdisk/su -c "cat /sys/firmware/fdt"' > boot.fdt
for stage in $(fdtget -l boot.fdt /bootstage); do
    node="/bootstage/$stage"
    name=$(fdtget -t s boot.fdt "$node" name)
    if value=$(fdtget -t u boot.fdt "$node" mark 2>/dev/null); then
        printf "%s mark %s µs\n" "$name" "$value"
    else
        value=$(fdtget -t u boot.fdt "$node" accum)
        printf "%s accum %s µs\n" "$name" "$value"
    fi
done
```

Wormdingler 的蓝牙控制器需要固件提供 `local-bd-address`。U-Boot 通过 `bluetooth0` 设备树别名，把 ChromeOS 固件写入的地址交给 Linux，保留 Android DTB 已有的有效地址。
