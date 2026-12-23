#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Build a raw Depthcharge disk image from the completed LineageOS product."""

import argparse
import gzip
import hashlib
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import tempfile
import xml.etree.ElementTree as ET


MIB = 1024 * 1024
SECTOR = 512
ALIGNMENT = 4 * MIB
SPARSE_MAGIC = b"\x3a\xff\x26\xed"
# Depthcharge boots directly into this kernel and the first-stage ramdisk.
# Storage, the internal panel and core Android drivers must be built in.
BOOT_KERNEL_CONFIG = (
    "ARM64_4K_PAGES", "BLK_DEV_INITRD", "RD_GZIP", "EFI_PARTITION",
    "QCOM_CLK_RPMH", "ARM_SMMU_QCOM", "MMC_SDHCI_MSM", "USB_DWC3_QCOM",
    "PHY_QCOM_QMP_COMBO", "USB_XHCI_HCD", "USB_ONBOARD_DEV", "USB_STORAGE", "USB_UAS",
    "BLK_DEV_SD", "QCOM_APCS_IPC", "TCG_TIS_SPI_CR50", "HW_RANDOM_TPM",
    "CROS_EC_SPI", "PWM_CROS_EC", "BACKLIGHT_PWM", "DRM_MSM_DSI",
    "DRM_PANEL_BOE_TV101WUM_NL6", "FRAMEBUFFER_CONSOLE_ROTATION",
    "LOGO_WORMDINGLER_CLUT224", "DMABUF_HEAPS_SYSTEM", "ANDROID_BINDER_IPC", "MEMFD_CREATE",
    "BLK_DEV_DM", "DM_DEFAULT_KEY", "EXT4_FS", "F2FS_FS", "EROFS_FS",
    "EROFS_FS_ZIP", "EROFS_FS_XATTR", "EROFS_FS_SECURITY", "LZ4_DECOMPRESS",
    "KEYBOARD_CROS_EC", "IIO_CROS_EC_SENSORS", "QCOM_TSENS", "QCOM_SPMI_ADC5",
    "QCOM_SPMI_ADC_TM5", "VIDEO_QCOM_CAMSS", "I2C_QCOM_CCI", "VIDEO_OV5675",
    "VIDEO_OV8856", "VIDEO_DW9714", "SC_LPASS_CORECC_7180", "SC_VIDEOCC_7180",
)
REQUIRED_VENDOR_MODULES = {"ath10k_snoc.ko", "hci_uart.ko", "venus-core.ko", "venus-dec.ko"}
READ_ONLY_PARTITIONS = ("system", "system_ext", "product", "vendor")
VENUS_FIRMWARE_SHA256 = "42b2409ceec61cbf73e61d37541ae307e986e8bb44f5043919dbecb3e59cceff"


def run(*args):
    subprocess.run(args, check=True)


def raw_image(source, destination):
    with source.open("rb") as image:
        if image.read(len(SPARSE_MAGIC)) != SPARSE_MAGIC:
            return source
    run("simg2img", source, destination)
    return destination


def align_up(size):
    return (size + ALIGNMENT - 1) // ALIGNMENT * ALIGNMENT


def check_vendor_modules(vendor):
    module_dir = Path("/vendor/lib/modules")
    extracted_modules = vendor / "lib/modules"
    files = {path.name for path in extracted_modules.iterdir() if path.is_file()}
    metadata = {"modules.alias", "modules.dep", "modules.softdep"}
    missing = (REQUIRED_VENDOR_MODULES | metadata) - files
    if missing:
        raise ValueError(f"vendor.img lacks kernel module files: {', '.join(sorted(missing))}")

    deps = (extracted_modules / "modules.dep").read_text()
    indexed = set()
    for line in deps.splitlines():
        module, separator, dependencies = line.partition(":")
        if not separator:
            raise ValueError(f"Malformed modules.dep entry: {line}")
        indexed.add(Path(module).name)
        for name in (module, *dependencies.split()):
            path = Path(name)
            if path.parent != module_dir or path.name not in files:
                raise ValueError(f"modules.dep references missing module {name}")
    # Android kernel builds may ship optional or test modules without a
    # modules.dep entry. The runtime modules used by this device must be
    # indexed, while unrelated packaged modules do not need to be rejected.
    missing = REQUIRED_VENDOR_MODULES - indexed
    if missing:
        raise ValueError(f"modules.dep lacks required entries for: {', '.join(sorted(missing))}")
    print("Verified Wi-Fi, Bluetooth and Venus modules and vendor dependency index", flush=True)


def check_fstab(ramdisk, vendor):
    early_fstab = subprocess.check_output(
        ["cpio", "--quiet", "--extract", "--to-stdout", "first_stage_ramdisk/fstab.wormdingler"],
        input=gzip.decompress(ramdisk.read_bytes()),
    )
    if early_fstab != (vendor / "etc/fstab.wormdingler").read_bytes():
        raise ValueError("The boot ramdisk and vendor fstab.wormdingler differ")
    entries = {fields[0]: fields[1:] for line in early_fstab.decode().splitlines()
               if (fields := line.split()) and not fields[0].startswith("#")}
    for name in READ_ONLY_PARTITIONS:
        entry = entries.get(name, [])
        if (entry[:3] != [f"/{name}", "erofs", "ro"] or len(entry) != 4 or
                not {"first_stage_mount", "logical"}.issubset(entry[3].split(","))):
            raise ValueError(f"The fstab lacks a first-stage EROFS mount for {name}")
    print("Verified matching first-stage and vendor EROFS mounts", flush=True)


def check_precompiled_policy(work):
    vendor_selinux = work / "vendor/etc/selinux"
    for partition, prefix in (("system/system", "plat"), ("system_ext", "system_ext"),
                              ("product", "product")):
        filename = f"{prefix}_sepolicy_and_mapping.sha256"
        actual = (work / partition / "etc/selinux" / filename).read_text().strip()
        precompiled = (vendor_selinux / f"precompiled_sepolicy.{filename}").read_text().strip()
        if not actual or actual != precompiled:
            raise ValueError(f"Precompiled SELinux policy has a mismatched {filename}")

    compiled = vendor_selinux / "precompiled_sepolicy"
    cil = work / "precompiled_sepolicy.cil"
    run("checkpolicy", "-M", "-b", "-C", "-o", cil, compiled)
    policy = cil.read_text()
    thermal_context = '(genfscon sysfs "/devices/virtual/thermal" (u object_r sysfs_thermal '
    if thermal_context not in policy:
        raise ValueError("Precompiled SELinux policy lacks the thermal sysfs context")
    for object_class in ("dir", "file"):
        rule = rf"\(allow hal_thermal_default sysfs_thermal \({object_class} \(([^)]*)\)\)\)"
        if not any({"open", "read", "getattr"} <= set(perms.split()) for perms in re.findall(rule, policy)):
            raise ValueError(f"Precompiled SELinux policy lacks Thermal HAL {object_class} read permissions")
    if '/cros-ec-sensorhub." (u object_r wormdingler_ec_sensors ' not in policy:
        raise ValueError("Precompiled SELinux policy lacks the probe-order-independent EC sensor hub label")
    if subprocess.check_output(["sepolicy-analyze", compiled, "permissive"]).strip():
        raise ValueError("The built vendor partition contains permissive SELinux domains")
    print("Verified the precompiled SELinux policy that init will load", flush=True)


def pack(product, destination):
    device_dir = Path(__file__).resolve().parent
    try:
        u_boot_binary = Path(os.environ["WORMDINGLER_UBOOT_BINARY"]).resolve(strict=True)
        u_boot_dtb = Path(os.environ["WORMDINGLER_UBOOT_DTB"]).resolve(strict=True)
    except KeyError as error:
        raise ValueError(f"Missing {error.args[0]} for the U-Boot first stage")
    for name in ("boot.img", "super.img", "userdata.img"):
        source = product / name
        if not source.is_file() or not source.stat().st_size:
            raise ValueError(f"Missing build artifact: {source}")

    with tempfile.TemporaryDirectory(prefix="wormdingler-disk-", dir=destination.parent) as tmp:
        work = Path(tmp)
        unpacked = work / "boot"
        boot_args = shlex.split(subprocess.check_output(
            ["unpack_bootimg", "--boot_img", product / "boot.img", "--out", unpacked,
             "--format=mkbootimg"], text=True))
        expected_cmdline = (device_dir / "kernel-cmdline.txt").read_text().split()
        if ("--cmdline" not in boot_args or
                boot_args[boot_args.index("--cmdline") + 1].split() != expected_cmdline):
            raise ValueError("Android boot.img command line differs from the board kernel-cmdline.txt")
        extract_config = (device_dir.parents[2] / "kernel/google/wormdingler/scripts/extract-ikconfig")
        kernel_config = set(subprocess.check_output([extract_config, unpacked / "kernel"],
                                                    text=True).splitlines())
        missing = [name for name in BOOT_KERNEL_CONFIG if f"CONFIG_{name}=y" not in kernel_config]
        if missing:
            raise ValueError(f"Boot kernel lacks built-in options: {', '.join(missing)}")
        if "CONFIG_VIDEO_QCOM_VENUS=m" not in kernel_config:
            raise ValueError("The Venus driver must load after the vendor firmware is available")
        super_image = raw_image(product / "super.img", work / "super.raw")
        userdata = raw_image(product / "userdata.img", work / "userdata.raw")
        report = subprocess.check_output(["lpdump", super_image], text=True)
        logical_partitions = set(re.findall(r"^\s*Name:\s+(\w+)\s*$", report, re.MULTILINE))
        missing = set(READ_ONLY_PARTITIONS) - logical_partitions
        if missing:
            raise ValueError(f"Missing logical partitions in super.img: {', '.join(sorted(missing))}")

        unpacked_super = work / "super"
        unpacked_super.mkdir()
        run("lpunpack", "-p", "system", "-p", "system_ext", "-p", "product", "-p", "vendor",
            super_image, unpacked_super)
        for name in READ_ONLY_PARTITIONS:
            image = unpacked_super / f"{name}.img"
            run("fsck.erofs", f"--extract={work / name}", "--no-preserve", image)
        vendor = work / "vendor"
        product_files = work / "product"
        system_ext = work / "system_ext"
        check_fstab(unpacked / "ramdisk", vendor)
        check_precompiled_policy(work)
        system_props = (work / "system/system/build.prop").read_text().splitlines()
        if "sys.use_memfd=true" not in system_props:
            raise ValueError("The boot kernel requires memfd for apps using the ashmem API")
        if os.environ.get("WORMDINGLER_SERIAL_SHELL") == "1":
            if "ro.debuggable=1" not in system_props:
                raise ValueError("The serial Shell requires ro.debuggable=1 in the built system")
            system_ext_props = (system_ext / "etc/build.prop").read_text()
            if "ro.adb.secure=1" not in system_ext_props.splitlines():
                raise ValueError("The debug build lacks ADB authentication")

        vendor_prop_text = (vendor / "build.prop").read_text()
        vendor_props = dict(line.split("=", 1) for line in vendor_prop_text.splitlines()
                            if line and not line.startswith("#") and "=" in line)
        if vendor_props.get("media.c2.hal.selection") != "aidl":
            raise ValueError("The build lacks the AIDL Codec2 backend selection")
        if vendor_props.get("ro.config.low_ram") == "true":
            raise ValueError("The tablet build must use the standard RAM profile")
        if vendor_props.get("ro.sf.lcd_density") != "240":
            raise ValueError("The tablet build lacks its 240 dpi display density")
        heap_suffixes = ("heapstartsize", "heapgrowthlimit", "heapsize",
                         "heaptargetutilization", "heapminfree", "heapmaxfree")
        missing_heap_props = [f"dalvik.vm.{suffix}" for suffix in heap_suffixes
                              if not vendor_props.get(f"dalvik.vm.{suffix}")]
        if missing_heap_props:
            raise ValueError(f"The tablet build lacks ART heap properties: {', '.join(missing_heap_props)}")
        if vendor_props["dalvik.vm.heapsize"] == "16m":
            raise ValueError("The tablet build uses the 16 MiB ART fallback heap limit")

        tablet_permissions = ET.parse(vendor / "etc/permissions/tablet_core_hardware.xml")
        tablet_features = {feature.get("name") for feature in tablet_permissions.getroot()
                           if feature.tag == "feature"}
        if not {"android.software.app_widgets", "android.software.picture_in_picture"} <= tablet_features:
            raise ValueError("The build lacks the tablet widget or picture-in-picture feature")
        freeform_xml = "etc/permissions/android.software.freeform_window_management.xml"
        freeform_permissions = (product_files / freeform_xml).read_text()
        if "android.software.freeform_window_management" not in freeform_permissions:
            raise ValueError("The tablet build lacks freeform window management")
        launcher = system_ext / "priv-app/Launcher3QuickStep/Launcher3QuickStep.apk"
        if not launcher.is_file():
            raise ValueError("The build lacks the standard Quickstep launcher")
        if (system_ext / "priv-app/Launcher3QuickStepGo").exists():
            raise ValueError("The tablet build includes the Go launcher")
        if (product_files / "overlay/WormdinglerGoFrameworkOverlay.apk").exists():
            raise ValueError("The tablet build includes the Go desktop windowing overlay")
        print("Verified the tablet launcher, feature declarations, display density and ART heap profile",
              flush=True)

        check_vendor_modules(vendor)
        supplicant_rc = "etc/init/android.hardware.wifi.supplicant-service.rc"
        supplicant_service = (vendor / supplicant_rc).read_text()
        if "interface aidl android.hardware.wifi.supplicant.ISupplicant/default" not in supplicant_service:
            raise ValueError("The built vendor partition lacks the AIDL Wi-Fi supplicant init service")
        vendor_init = (vendor / "etc/init/init.wormdingler.rc").read_text()
        if vendor_init != (device_dir / "init.wormdingler.rc").read_text():
            raise ValueError("The built vendor partition contains a stale Wormdingler init file")
        boot_alias = "symlink /dev/block/by-name/android_boot /dev/block/by-name/boot"
        if boot_alias not in {line.strip() for line in vendor_init.splitlines()}:
            raise ValueError("The built vendor partition lacks the Android boot alias for Magisk")
        for directory in ("/data/vendor/wifi", "/data/vendor/wifi/wpa", "/data/vendor/wifi/wpa/sockets"):
            if f"mkdir {directory} 0770 wifi wifi" not in vendor_init:
                raise ValueError(f"The built vendor partition does not initialize {directory}")
        if not all((vendor / "firmware" / name).is_file()
                   for name in ("regulatory.db", "regulatory.db.p7s")):
            raise ValueError("The built vendor partition lacks the signed Wi-Fi regulatory database")
        print("Verified Wi-Fi service, data directories and regulatory database", flush=True)

        if not (product_files / "app/Aperture/Aperture.apk").is_file():
            raise ValueError("The product partition lacks the Aperture camera app")
        if not all((vendor / path).is_file() for path in
                   ("lib64/egl/libEGL_mesa.so", "lib64/hw/vulkan.freedreno.so")):
            raise ValueError("The vendor partition lacks the Mesa EGL or Freedreno Vulkan driver")
        venus_firmware = vendor / "firmware/qcom/venus-5.4/venus.mbn"
        if hashlib.sha256(venus_firmware.read_bytes()).hexdigest() != VENUS_FIRMWARE_SHA256:
            raise ValueError("The vendor partition lacks the validated SC7180 Venus firmware (00058-PROD-4)")
        codec_manifest = ET.parse(vendor / "etc/vintf/manifest/android.hardware.media.c2-service-v4l2.xml")
        if not any(hal.get("format") == "aidl" and
                   hal.findtext("name") == "android.hardware.media.c2" and
                   hal.findtext("fqname") == "IComponentStore/default"
                   for hal in codec_manifest.findall("hal")):
            raise ValueError("The vendor partition lacks the AIDL V4L2 Codec2 store declaration")
        codecs = ET.parse(vendor / "etc/media_codecs_c2.xml")
        codec_names = {codec.get("name") for codec in codecs.findall("./Decoders/MediaCodec")}
        if not {"c2.v4l2.avc.decoder", "c2.v4l2.hevc.decoder", "c2.v4l2.vp8.decoder",
                "c2.v4l2.vp9.decoder"} <= codec_names:
            raise ValueError("The vendor partition lacks the configured V4L2 decoders")
        codec_policy = vendor / "etc/seccomp_policy/android.hardware.media.c2-default-seccomp_policy"
        if "ppoll: 1" not in codec_policy.read_text().splitlines():
            raise ValueError("The arm64 Codec2 seccomp policy lacks ppoll(2)")
        thermal_binary = vendor / "bin/hw/android.hardware.thermal-service.wormdingler"
        thermal_rc = vendor / "etc/init/thermal.rc"
        thermal_manifest = vendor / "etc/vintf/manifest/thermal.xml"
        usb_host_permission = vendor / "etc/permissions/android.hardware.usb.host.xml"
        thermal_library = vendor / "lib64/android.hardware.thermal-V3-ndk.so"
        if not all(path.is_file() and path.stat().st_size for path in
                   (thermal_binary, thermal_rc, thermal_manifest, usb_host_permission,
                    thermal_library)):
            raise ValueError("The vendor partition lacks required Thermal HAL or USB host artifacts")
        system_bin = work / "system/system/bin"
        installer = system_bin / "wormdingler-install-emmc"
        if not installer.is_file():
            raise ValueError("The system partition lacks the eMMC installer")
        installer_text = installer.read_text()
        if not {"--plan-upgrade", "--upgrade"} <= set(installer_text.split()):
            raise ValueError("The eMMC installer lacks the upgrade path")
        writer = (system_bin / "wormdingler-install-emmc-write").read_bytes()
        if not writer.startswith(b"\x7fELF") or any(marker not in writer for marker in (
            b"--upgrade\0", b"android_boot lacks a standard Android boot header\0",
        )):
            raise ValueError("The system eMMC writer lacks the two-stage upgrade interface")

        required_labels = {
            "/bin/hw/android.hardware.media.c2-service-v4l2": "mediacodec_exec",
            "/bin/hw/android.hardware.thermal-service.wormdingler": "hal_thermal_default_exec",
            "/bin/wormdingler-camera-labels": "wormdingler_camera_labels_exec",
            "/bin/hw/android.hardware.graphics.allocator-service.minigbm":
                "hal_graphics_allocator_default_exec",
            "/lib64/hw/mapper.minigbm.so": "same_process_hal_file",
            "/lib64/libdrm.so": "same_process_hal_file",
            "/lib64/libminigbm_gralloc.so": "same_process_hal_file",
        }
        for path, label in required_labels.items():
            attributes = subprocess.check_output(
                ["wormdingler-erofs-label", unpacked_super / "vendor.img", path], text=True
            ).strip()
            if attributes != f"u:object_r:{label}:s0":
                raise ValueError(f"The built vendor partition lacks label {label} on {path}")
        service_contexts = (vendor / "etc/selinux/vendor_service_contexts").read_text()
        mapper_context = ["mapper/minigbm", "u:object_r:hal_graphics_mapper_service:s0"]
        if not any(line.split() == mapper_context for line in service_contexts.splitlines()):
            raise ValueError("The built vendor partition lacks the mapper/minigbm service label")
        effects = (vendor / "etc/audio_effects_config.xml").read_text()
        if "<audio_effects_conf" not in effects:
            raise ValueError("The built vendor partition lacks the AIDL audio effects configuration")
        audio_prop = "ro.hardware.audio.tinyalsa.continuous_output"
        if vendor_props.get(audio_prop) != "true":
            raise ValueError("The built vendor partition lacks the continuous speaker output setting")
        audio_apex = work / "audio-apex"
        run("deapexer", "--debugfs_path", shutil.which("debugfs_static"),
            "--fsckerofs_path", shutil.which("fsck.erofs"), "extract",
            vendor / "apex/com.android.hardware.audio.apex", audio_apex)
        audio_service = audio_apex / "bin/hw/android.hardware.audio.service-aidl.example"
        if audio_prop.encode() + bytes(1) not in audio_service.read_bytes():
            raise ValueError("The audio APEX lacks the continuous speaker output implementation")
        print("Verified graphics SELinux labels and audio effects configuration in vendor.img",
              flush=True)
        print("Verified the V4L2 Codec2 seccomp policy and thermal HAL artifacts", flush=True)

        u_boot_config = work / "u-boot-cmdline.txt"
        u_boot_config.write_text("console=ttyMSM0,115200n8\n")
        kernel = work / "vmlinuz.kpart"
        run("sh", device_dir / "pack-uboot-kernel.sh", u_boot_binary, u_boot_dtb,
            u_boot_config, kernel)
        android_boot = work / "android_boot.img"
        android_boot_size = 64 * MIB
        boot_size = (product / "boot.img").stat().st_size
        if boot_size > android_boot_size:
            raise ValueError(
                f"The Android second-stage boot image ({boot_size} bytes) exceeds android_boot ({android_boot_size} bytes)"
            )
        with android_boot.open("wb") as target, (product / "boot.img").open("rb") as source:
            shutil.copyfileobj(source, target)
            target.truncate(android_boot_size)
        print("Packed U-Boot first stage and a fixed-size Android second-stage boot image",
              flush=True)

        metadata = work / "metadata.img"
        with metadata.open("wb") as image:
            image.truncate(64 * MIB)
        run("mke2fs", "-q", "-t", "ext4", "-b", "4096", "-L", "metadata", metadata)

        partitions = (
            ("KERN-A", "kernel", 128 * MIB, kernel),
            ("android_boot", "data", 64 * MIB, android_boot),
            ("misc", "data", 16 * MIB, None),
            ("metadata", "data", 64 * MIB, metadata),
            ("super", "data", align_up(super_image.stat().st_size), super_image),
            ("userdata", "data", align_up(userdata.stat().st_size), userdata),
        )
        image_path = work / "lineage.img"
        with image_path.open("wb") as image:
            image.truncate(2 * ALIGNMENT + sum(size for _, _, size, _ in partitions))
        run("cgpt", "create", image_path)
        start = ALIGNMENT
        for index, (label, kind, size, payload) in enumerate(partitions, start=1):
            args = ["cgpt", "add", "-i", str(index), "-b", str(start // SECTOR),
                    "-s", str(size // SECTOR), "-t", kind, "-l", label]
            if kind == "kernel":
                args.extend(["-P", "15", "-S", "1"])
            run(*args, image_path)
            if payload is not None:
                if payload.stat().st_size > size:
                    raise ValueError(f"{payload.name} exceeds the {label} partition")
                run("dd", f"if={payload}", f"of={image_path}", "bs=4M",
                    f"seek={start // ALIGNMENT}", "conv=notrunc,sparse", "status=none")
            start += size

        run("cgpt", "boot", "-p", "-i", "1", image_path)
        run("cgpt", "show", image_path)
        packed_kernel = work / "packed-kernel"
        run("dd", f"if={image_path}", f"of={packed_kernel}", "bs=4M", "skip=1", "count=32",
            "status=none")
        devkey = Path(os.environ.get(
            "WORMDINGLER_BOOT_VERIFY_KEY",
            "/usr/share/vboot/devkeys/kernel_subkey.vbpubk",
        ))
        if not devkey.is_file():
            raise ValueError(f"Missing vboot verification key: {devkey}")
        run("futility", "vbutil_kernel", "--verify", packed_kernel, "--signpubkey", devkey)
        os.link(image_path, destination)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("product_out", type=Path)
    parser.add_argument("output_img", type=Path)
    args = parser.parse_args()
    try:
        pack(args.product_out.resolve(strict=True), args.output_img.absolute())
    except (OSError, ValueError, ET.ParseError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
