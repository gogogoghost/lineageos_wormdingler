# SPDX-License-Identifier: Apache-2.0

WORMDINGLER_DEVICE := device/google/wormdingler

$(call inherit-product, vendor/google/wormdingler/wormdingler-vendor.mk)
$(call inherit-product, hardware/interfaces/audio/aidl/default/audio_effects.mk)

PRODUCT_SOONG_NAMESPACES += \
    external/v4l2_codec2 \
    hardware/qcom/wlan \
    hardware/qcom/wlan/legacy

PRODUCT_USE_DYNAMIC_PARTITIONS := true
PRODUCT_BUILD_SUPER_PARTITION := true

# This kernel provides memfd for shared memory, including for older apps.
PRODUCT_SYSTEM_PROPERTIES += sys.use_memfd=true

PRODUCT_PACKAGES += \
    mke2fs \
    sgdisk \
    wormdingler-install-emmc \
    wormdingler-boot-tool \
    wormdingler-extract-boot \
    wormdingler-merge-boot

ifeq ($(TARGET_BUILD_VARIANT),user)
PRODUCT_PACKAGES += wormdingler-magisk-manager-payload
endif

PRODUCT_ARTIFACT_PATH_REQUIREMENT_ALLOWED_LIST += \
    system/bin/wormdingler-install-emmc \
    system/bin/wormdingler-install-emmc-write \
    system/bin/wormdingler-boot-tool \
    system/bin/wormdingler-extract-boot \
    system/bin/wormdingler-merge-boot

PRODUCT_COPY_FILES += \
    $(WORMDINGLER_DEVICE)/fstab.wormdingler:$(TARGET_COPY_OUT_RAMDISK)/first_stage_ramdisk/fstab.wormdingler \
    $(WORMDINGLER_DEVICE)/fstab.wormdingler:$(TARGET_COPY_OUT_VENDOR)/etc/fstab.wormdingler \
    $(WORMDINGLER_DEVICE)/init.wormdingler.rc:$(TARGET_COPY_OUT_VENDOR)/etc/init/init.wormdingler.rc \
    $(WORMDINGLER_DEVICE)/ueventd.wormdingler.rc:$(TARGET_COPY_OUT_VENDOR)/etc/ueventd.rc \
    $(WORMDINGLER_DEVICE)/etc/sensors/hals.conf:$(TARGET_COPY_OUT_VENDOR)/etc/sensors/hals.conf \
    $(WORMDINGLER_DEVICE)/etc/sensors/sensor_hal_configuration.xml:$(TARGET_COPY_OUT_VENDOR)/etc/sensors/sensor_hal_configuration.xml \
    $(WORMDINGLER_DEVICE)/etc/sensors/wormdingler-features.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/wormdingler-sensors.xml \
    $(WORMDINGLER_DEVICE)/idc/Vendor_0603_Product_604a.idc:$(TARGET_COPY_OUT_VENDOR)/usr/idc/Vendor_0603_Product_604a.idc \
    $(WORMDINGLER_DEVICE)/etc/camera_hal.yaml:$(TARGET_COPY_OUT_VENDOR)/etc/libcamera/camera_hal.yaml \
    $(WORMDINGLER_DEVICE)/etc/media_codecs_c2.xml:$(TARGET_COPY_OUT_VENDOR)/etc/media_codecs_c2.xml \
    $(WORMDINGLER_DEVICE)/etc/codec2-seccomp.policy:$(TARGET_COPY_OUT_VENDOR)/etc/seccomp_policy/android.hardware.media.c2-extended-seccomp_policy \
    $(WORMDINGLER_DEVICE)/etc/audio_policy_configuration.xml:$(TARGET_COPY_OUT_VENDOR)/etc/audio_policy_configuration.xml \
    frameworks/av/services/audiopolicy/config/bluetooth_audio_policy_configuration_7_0.xml:$(TARGET_COPY_OUT_VENDOR)/etc/bluetooth_audio_policy_configuration_7_0.xml \
    frameworks/av/services/audiopolicy/config/default_volume_tables.xml:$(TARGET_COPY_OUT_VENDOR)/etc/default_volume_tables.xml \
    frameworks/av/services/audiopolicy/config/audio_policy_volumes.xml:$(TARGET_COPY_OUT_VENDOR)/etc/audio_policy_volumes.xml \
    frameworks/av/services/audiopolicy/config/r_submix_audio_policy_configuration.xml:$(TARGET_COPY_OUT_VENDOR)/etc/r_submix_audio_policy_configuration.xml \
    frameworks/av/services/audiopolicy/config/usb_audio_policy_configuration.xml:$(TARGET_COPY_OUT_VENDOR)/etc/usb_audio_policy_configuration.xml \
    frameworks/native/data/etc/tablet_core_hardware.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/tablet_core_hardware.xml \
    frameworks/native/data/etc/android.hardware.bluetooth.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.hardware.bluetooth.xml \
    frameworks/native/data/etc/android.hardware.camera.front.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.hardware.camera.front.xml \
    frameworks/native/data/etc/android.hardware.camera.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.hardware.camera.xml \
    frameworks/native/data/etc/android.hardware.usb.host.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.hardware.usb.host.xml \
    frameworks/native/data/etc/android.hardware.vulkan.compute-0.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.hardware.vulkan.compute-0.xml \
    frameworks/native/data/etc/android.hardware.vulkan.level-1.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.hardware.vulkan.level-1.xml \
    frameworks/native/data/etc/android.hardware.vulkan.version-1_3.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.hardware.vulkan.version-1_3.xml \
    frameworks/native/data/etc/android.hardware.wifi.xml:$(TARGET_COPY_OUT_VENDOR)/etc/permissions/android.hardware.wifi.xml

$(call soong_config_set,minigbm,platform,msm)
PRODUCT_PACKAGES += \
    Aperture \
    android.hardware.bluetooth-service.default \
    android.hardware.camera.provider-service.lineage \
    android.hardware.graphics.allocator-service.minigbm \
    android.hardware.health-service.example \
    android.hardware.light-service.lineage \
    android.hardware.media.c2-service-v4l2 \
    android.hardware.sensors-service.multihal \
    android.hardware.sensors@2.1-trogdor-subhal \
    android.hardware.thermal-service.wormdingler \
    android.hardware.wifi-service \
    camera.libcamera \
    com.android.hardware.audio \
    com.android.hardware.gatekeeper.nonsecure \
    com.android.hardware.graphics.composer.drm_hwcomposer \
    com.android.hardware.keymint.rust_nonsecure \
    gralloc.minigbm \
    hostapd \
    ipa_softisp \
    libcamera_softisp_tuning \
    mapper.minigbm \
    qrtr-cfg \
    qrtr-ns \
    rmtfs \
    tinymix \
    tqftpserv \
    wificond \
    wormdingler-camera-labels \
    wormdingler-mic-init \
    wpa_supplicant \
    wpa_supplicant.conf

PRODUCT_VENDOR_PROPERTIES += \
    media.c2.hal.selection=aidl \
    ro.hardware.audio.tinyalsa.period_count=2 \
    ro.hardware.audio.tinyalsa.continuous_output=true \
    ro.hardware.audio.tinyalsa.speaker_device=1 \
    ro.hardware.camera=libcamera \
    ro.hardware.egl=mesa \
    ro.hardware.gralloc=minigbm \
    ro.hardware.vulkan=freedreno \
    ro.opengles.version=196610 \
    ro.sf.lcd_density=240 \
    ro.vendor.v4l2_codec2.decode_concurrent_instances=2 \
    ro.vendor.v4l2_codec2.decoder.supported.h264=true \
    ro.vendor.v4l2_codec2.decoder.supported.hevc=true \
    ro.vendor.v4l2_codec2.decoder.supported.vp8=true \
    ro.vendor.v4l2_codec2.decoder.supported.vp9=true \
    vendor.hwc.backend_override=client \
    vendor.minigbm.debug=nocompression \
    wifi.interface=wlan0
