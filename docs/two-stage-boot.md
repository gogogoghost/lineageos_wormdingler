# 两阶段启动链

Duet 3 的 ChromeOS 开发者模式从 vboot `KERN-A` 启动。`KERN-A` 承载带 Wormdingler DTB 的 U-Boot 第一阶段。Depthcharge 将它选中的 `KERN-A` 分区 UUID 写到交接设备树的 `/chosen/bootargs` 中，U-Boot 据此定位启动盘，只读取该盘上的标准 Android 第二阶段 `android_boot`。

封装脚本在 vboot 配置中加入 `wormdingler.kern_guid=%U`，由 Depthcharge 展开 `%U`。U-Boot 先核对内置 eMMC `mmc1` 的 `KERN-A`，匹配时直接读取内置盘。需要查找 USB 时，U-Boot 在已枚举的盘中寻找匹配的 `KERN-A`，再切换到对应 USB 设备号。缺失、无效或未匹配的 UUID 会停止 Android 交接并进入 Fastboot。两块盘必须使用不同的 GPT 分区 UUID。写盘和安装脚本为新盘生成独立 UUID，保留数据升级会检查两盘 UUID 不同。布局顺序为 `KERN-A`、`android_boot`、`misc`、`metadata`、`super`、`userdata`。

自动启动的第一次 USB 扫描保留各 Hub 的电源稳定时间，随后最多等待 300 毫秒判断端口连接。如果快速扫描未能定位匹配的盘，U-Boot 用默认 1,000 毫秒的连接等待重扫 USB。手动 `usb start` 与 Fastboot 使用默认连接等待。串口分别记录第一次扫描和完整重扫的时间。

这让 Magisk 只需要修补标准 Android boot image。更新 Magisk 时不需要重新签署或重建 `KERN-A`，也不会改动 U-Boot 第一阶段。`android_boot` 分区本身就是标准 Android 启动镜像，既可通过 `/dev/block/by-name/boot` 别名在 Magisk App 中直接安装，也可直接导出该分区镜像进行修补并写回，无需提取或合并工具。

构建脚本基于 U-Boot v2025.01。打包脚本为 `u-boot-dtb.bin` 添加 ARM64 Image 头和入口跳板，再与板级 DTB 一起装入 FIT，最后生成 vboot 签名的 `KERN-A`。Depthcharge 从 FIT 选择对应机型的配置，再进入 U-Boot。

## U-Boot 内存布局

U-Boot 将 `android_boot` 读入 `0xA0000000`，并通过 `kernel_addr_r=0x88000000` 将 Android 内核放到源镜像之外，并把 KERN-A 的 PARTUUID 注入 Android 命令行，确保 Android init 能定位启动磁盘。这样 `bootm` 在提取 ramdisk 和 DTB 前不会覆盖 Android boot image 的后续内容。

U-Boot 先读取 `android_boot` 的前 4 KiB，再把 `abootimg get size` 返回的字节数向上取整为 512 字节扇区。`setexpr` 按十六进制解析操作数，因此计算使用 `+ 0x1ff` 和 `/ 0x200`。USB 和 eMMC 共用这段计算。算出的扇区数必须在分区范围内，无法解析镜像长度时回退到读取整个分区。

发布和诊断构建均在驱动探测前初始化 QUP UART 时钟、引脚和 USB Hub 供电。发布构建使用日志级别 4，保留启动阶段和耗时输出。设置 `WORMDINGLER_UBOOT_DEBUG=1` 可启用早期 UART 提示、日志级别 7 和控制台记录。使用 SuzyQable 时，在 Cr50 串口通过 `ccdstate` 检查 AP UART，另在 AP 串口采集 115200 8N1 输出。若串口出现异常，使用该次构建的 `u-boot` ELF 及日志中标为 `(reloc)` 的地址运行 `addr2line -afi -e u-boot ADDRESS`。

SC7180 GCC 的 USB2 PHY 复位寄存器偏移是 `0x26000` 和 `0x26004`，与板级 Linux 驱动的复位表一致。`0x12000` 所在区段属于 SDCC1，USB 扫描期间误写会影响 eMMC，可能在 `bootm` 的设备清理阶段触发 SError。排查交接复位时，应继续采集 `Starting kernel ...` 之后的串口输出，直到看到 Linux 自身的日志。

诊断版确认 eMMC 是启动盘后，将最近一次检查点和内存中的控制台输出保存到 eMMC `misc` 最后 64 KiB。若 Android 未启动，可从外置盘恢复后通过 ADB 读取。检查点只会在 eMMC 初始化并识别分区后写入。每次新检查点替换上一次，头部的 `console_overflow` 标明记录缓冲区是否已满。发布模式不写入这块区域。

```sh
adb -s "$serial" exec-out '/debug_ramdisk/su -c "dd if=/dev/block/mmcblk1p3 bs=65536 skip=255 count=1 status=none"' > u-boot-emmc.bin
tr -d '\000' < u-boot-emmc.bin
```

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
