#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Validate Wormdingler files that are easy to omit from target-files-package."""

import argparse
import hashlib
import json
from pathlib import Path
from zipfile import ZipFile


REQUIRED = {
    "VENDOR/bin/hw/android.hardware.thermal-service.wormdingler":
        "vendor/bin/hw/android.hardware.thermal-service.wormdingler 0 2000 755 capabilities=0x0",
    "VENDOR/etc/init/thermal.rc": "vendor/etc/init/thermal.rc 0 0 644 capabilities=0x0",
    "VENDOR/etc/vintf/manifest/thermal.xml":
        "vendor/etc/vintf/manifest/thermal.xml 0 0 644 capabilities=0x0",
    "VENDOR/etc/permissions/android.hardware.usb.host.xml":
        "vendor/etc/permissions/android.hardware.usb.host.xml 0 0 644 capabilities=0x0",
    "VENDOR/lib64/android.hardware.thermal-V3-ndk.so":
        "vendor/lib64/android.hardware.thermal-V3-ndk.so 0 0 644 capabilities=0x0",
    "VENDOR/etc/seccomp_policy/android.hardware.media.c2-extended-seccomp_policy":
        "vendor/etc/seccomp_policy/android.hardware.media.c2-extended-seccomp_policy 0 0 644 capabilities=0x0",
}
SYSTEM_REQUIRED = {
    "SYSTEM/bin/wormdingler-install-emmc":
        "system/bin/wormdingler-install-emmc 0 2000 755 capabilities=0x0",
    "SYSTEM/bin/wormdingler-install-emmc-write":
        "system/bin/wormdingler-install-emmc-write 0 2000 755 capabilities=0x0",
}
PRODUCT_ARTIFACTS = {
    "BOOT/kernel": "kernel",
    "BOOT/dtb": "dtb.img",
    "VENDOR/apex/com.android.hardware.audio.apex": "vendor/apex/com.android.hardware.audio.apex",
    "VENDOR/build.prop": "vendor/build.prop",
    "VENDOR/etc/selinux/precompiled_sepolicy": "vendor/etc/selinux/precompiled_sepolicy",
    "VENDOR/etc/selinux/vendor_property_contexts": "vendor/etc/selinux/vendor_property_contexts",
    "VENDOR/firmware/qcom/venus-5.4/venus.mbn": "vendor/firmware/qcom/venus-5.4/venus.mbn",
    "VENDOR/lib64/egl/libEGL_mesa.so": "vendor/lib64/egl/libEGL_mesa.so",
    "VENDOR/lib64/hw/vulkan.freedreno.so": "vendor/lib64/hw/vulkan.freedreno.so",
    "VENDOR/lib64/libv4l2_codec2_v4l2.so": "vendor/lib64/libv4l2_codec2_v4l2.so",
}


def read_required(archive, name):
    if name not in archive.namelist():
        raise ValueError(f"target-files is missing {name}")
    return archive.read(name)


def validate(target_files, product_out=None):
    board = Path(__file__).resolve().parents[1] / "device/google/wormdingler"
    expected_cmdline = (board / "kernel-cmdline.txt").read_text().split()
    with ZipFile(target_files) as archive:
        names = archive.namelist()
        if read_required(archive, "BOOT/cmdline").decode().split() != expected_cmdline:
            raise ValueError("Stale BOOT/cmdline; rebuild target-files-package with the board kernel-cmdline.txt")
        vendor_init = "VENDOR/etc/init/init.wormdingler.rc"
        if read_required(archive, vendor_init) != (board / "init.wormdingler.rc").read_bytes():
            raise ValueError(f"Stale {vendor_init}; rebuild target-files-package with the board init file")
        for name in (*REQUIRED, *SYSTEM_REQUIRED):
            if names.count(name) != 1:
                raise ValueError(f"target-files must contain exactly one {name}")

        if product_out is not None:
            artifacts = PRODUCT_ARTIFACTS.copy()
            for name in REQUIRED:
                artifacts[name] = name.replace("VENDOR/", "vendor/", 1)
            for name in SYSTEM_REQUIRED:
                artifacts[name] = name.replace("SYSTEM/", "system/", 1)
            module_entries = {name for name in names
                              if name.startswith("VENDOR/lib/modules/") and not name.endswith("/")}
            module_dir = product_out / "vendor/lib/modules"
            built_modules = {f"VENDOR/lib/modules/{file.relative_to(module_dir).as_posix()}"
                             for file in module_dir.rglob("*") if file.is_file()}
            if not built_modules or module_entries != built_modules:
                raise ValueError("Stale VENDOR/lib/modules file list; rebuild target-files-package")
            artifacts.update({name: name.replace("VENDOR/", "vendor/", 1) for name in module_entries})
            for name, relative in artifacts.items():
                built_path = product_out / relative
                if not built_path.is_file():
                    raise ValueError(f"Missing built artifact {built_path} for {name}")
                with archive.open(name) as zipped, built_path.open("rb") as built:
                    packaged_hash = hashlib.file_digest(zipped, "sha256").digest()
                    if packaged_hash != hashlib.file_digest(built, "sha256").digest():
                        raise ValueError(f"Stale target-files entry {name}; rebuild target-files-package from {product_out}")

        filesystem_config = read_required(archive, "META/vendor_filesystem_config.txt").decode()
        entries = {" ".join(line.split()) for line in filesystem_config.splitlines()}
        missing_config = [entry for entry in REQUIRED.values() if entry not in entries]
        if missing_config:
            raise ValueError(
                "META/vendor_filesystem_config.txt lacks: " + ", ".join(missing_config)
            )
        system_config = read_required(archive, "META/filesystem_config.txt").decode()
        entries = {" ".join(line.split()) for line in system_config.splitlines()}
        missing_config = [entry for entry in SYSTEM_REQUIRED.values() if entry not in entries]
        if missing_config:
            raise ValueError(
                "META/filesystem_config.txt lacks: " + ", ".join(missing_config)
            )

        policy = read_required(
            archive,
            "VENDOR/etc/seccomp_policy/android.hardware.media.c2-default-seccomp_policy",
        ).decode().splitlines()
        if "ppoll: 1" not in policy:
            raise ValueError("The arm64 Codec2 seccomp policy lacks ppoll(2)")

        contexts = read_required(archive, "VENDOR/etc/selinux/vendor_file_contexts").decode()
        thermal_path = r"/vendor/bin/hw/android\.hardware\.thermal-service\.wormdingler"
        thermal_label = "u:object_r:hal_thermal_default_exec:s0"
        if [thermal_path, thermal_label] not in [line.split() for line in contexts.splitlines()]:
            raise ValueError("vendor_file_contexts lacks the Wormdingler Thermal HAL label")
        compiled_contexts = read_required(archive, "META/file_contexts.bin")
        if thermal_path.encode() + bytes(1) not in compiled_contexts:
            raise ValueError("META/file_contexts.bin lacks the Wormdingler Thermal HAL path")
        thermal_sysfs = b"/devices/virtual/thermal"
        for name in ("vendor_sepolicy.cil", "precompiled_sepolicy"):
            policy = read_required(archive, f"VENDOR/etc/selinux/{name}")
            if thermal_sysfs not in policy:
                raise ValueError(f"{name} lacks the Wormdingler thermal sysfs rule")
        vendor_cil = read_required(archive, "VENDOR/etc/selinux/vendor_sepolicy.cil")
        if b'/cros-ec-sensorhub." (u object_r wormdingler_ec_sensors ' not in vendor_cil:
            raise ValueError("vendor_sepolicy.cil lacks the probe-order-independent EC sensor hub label")
        if b"wormdingler_stylus_battery" not in vendor_cil:
            raise ValueError("vendor_sepolicy.cil lacks the stylus battery SELinux type")

        extended_seccomp = read_required(
            archive,
            "VENDOR/etc/seccomp_policy/android.hardware.media.c2-extended-seccomp_policy",
        )
        if not extended_seccomp.strip():
            raise ValueError("The extended Codec2 seccomp policy is empty")

        dependencies = json.loads(
            (Path(__file__).resolve().parents[1] / "vendor/dependencies.json").read_text()
        )
        venus_expected = dependencies["venus"]["payload_sha256"]
        venus_actual = hashlib.sha256(
            read_required(archive, "VENDOR/firmware/qcom/venus-5.4/venus.mbn")
        ).hexdigest()
        if venus_actual != venus_expected:
            raise ValueError(
                f"VENDOR venus.mbn SHA-256 mismatch: {venus_actual} != {venus_expected}"
            )

        audio_prop = "ro.hardware.audio.tinyalsa.continuous_output"
        vendor_props = read_required(archive, "VENDOR/build.prop").decode().splitlines()
        for expected_prop in (
            f"{audio_prop}=true",
            "ro.hardware.audio.tinyalsa.speaker_device=1",
            "ro.hardware.audio.tinyalsa.period_count=2",
            "media.c2.hal.selection=aidl",
            "ro.vendor.v4l2_codec2.decoder.supported.h264=true",
            "ro.vendor.v4l2_codec2.decoder.supported.hevc=true",
            "ro.vendor.v4l2_codec2.decoder.supported.vp8=true",
            "ro.vendor.v4l2_codec2.decoder.supported.vp9=true",
        ):
            if expected_prop not in vendor_props:
                raise ValueError(f"VENDOR/build.prop lacks {expected_prop}")
        property_contexts = read_required(archive, "VENDOR/etc/selinux/vendor_property_contexts")
        for line in property_contexts.decode().splitlines():
            if line.split() == [audio_prop, "u:object_r:vendor_wormdingler_audio_prop:s0", "exact", "bool"]:
                break
        else:
            raise ValueError("vendor_property_contexts lacks the continuous speaker output label")

        codecs = read_required(archive, "VENDOR/etc/media_codecs_c2.xml").decode()
        for codec in ("c2.v4l2.avc.decoder", "c2.v4l2.hevc.decoder",
                      "c2.v4l2.vp8.decoder", "c2.v4l2.vp9.decoder"):
            if codec not in codecs:
                raise ValueError(f"media_codecs_c2.xml lacks {codec}")

        installer = read_required(archive, "SYSTEM/bin/wormdingler-install-emmc").decode()
        for option in ("--plan-upgrade", "--upgrade"):
            if option not in installer:
                raise ValueError(f"wormdingler-install-emmc lacks {option}")
        writer = read_required(archive, "SYSTEM/bin/wormdingler-install-emmc-write")
        # These strings are used by the writer when parsing the upgrade arguments
        # and validating the separate Android boot partition.
        if not writer.startswith(b"\x7fELF") or any(marker not in writer for marker in (
            b"--upgrade\0", b"android_boot lacks a standard Android boot header\0",
        )):
            raise ValueError("wormdingler-install-emmc-write lacks the two-stage upgrade interface")

    print(f"Validated target-files hardware and filesystem metadata: {Path(target_files)}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("target_files", type=Path)
    parser.add_argument("--product-out", type=Path)
    args = parser.parse_args()
    try:
        validate(args.target_files, args.product_out)
    except (OSError, KeyError, ValueError) as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
