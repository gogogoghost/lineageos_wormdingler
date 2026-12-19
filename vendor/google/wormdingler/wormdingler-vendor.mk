# SPDX-License-Identifier: Apache-2.0

PRODUCT_SOONG_NAMESPACES += vendor/google/wormdingler

# The built-in cfg80211 driver loads the signed database before /vendor mounts.
PRODUCT_COPY_FILES += \
    vendor/google/wormdingler/firmware/regdb/regulatory.db:$(TARGET_COPY_OUT_RAMDISK)/lib/firmware/regulatory.db \
    vendor/google/wormdingler/firmware/regdb/regulatory.db.p7s:$(TARGET_COPY_OUT_RAMDISK)/lib/firmware/regulatory.db.p7s \
    vendor/google/wormdingler/firmware/regdb/regulatory.db:$(TARGET_COPY_OUT_VENDOR)/firmware/regulatory.db \
    vendor/google/wormdingler/firmware/regdb/regulatory.db.p7s:$(TARGET_COPY_OUT_VENDOR)/firmware/regulatory.db.p7s

# Load Adreno firmware from vendor after the initial panel modeset, as on postmarketOS.
PRODUCT_PACKAGES += \
    wormdingler_fw_board_2_bin \
    wormdingler_fw_firmware_5_bin \
    wormdingler_fw_wlanmdsp_mbn \
    wormdingler_fw_crbtfw32_tlv \
    wormdingler_fw_crnv32_bin \
    wormdingler_fw_crnv32u_bin \
    wormdingler_fw_a630_gmu_bin \
    wormdingler_fw_a630_sqe_fw \
    wormdingler_fw_mba_mbn \
    wormdingler_fw_qdsp6sw_mbn \
    wormdingler_fw_venus_mbn \
    dri_gbm \
    libEGL_mesa \
    libGLESv1_CM_mesa \
    libGLESv2_mesa \
    libgallium_dri \
    libgbm_mesa \
    libhardware.vendor \
    vulkan.freedreno
