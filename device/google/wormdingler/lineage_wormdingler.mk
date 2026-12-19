# SPDX-License-Identifier: Apache-2.0

$(call inherit-product, $(SRC_TARGET_DIR)/product/core_64_bit_only.mk)
$(call inherit-product, $(SRC_TARGET_DIR)/product/full_base.mk)
$(call inherit-product, vendor/lineage/config/common_mini_tablet_wifionly.mk)
$(call inherit-product, frameworks/native/build/tablet-10in-xhdpi-2048-dalvik-heap.mk)
$(call inherit-product, device/google/wormdingler/device.mk)

# Keep the AOSP debug console and authenticated ADB root available in userdebug.
PRODUCT_NOT_DEBUGGABLE_IN_USERDEBUG := false

PRODUCT_NAME := lineage_wormdingler
PRODUCT_DEVICE := wormdingler
PRODUCT_BRAND := Lenovo
PRODUCT_MODEL := Chromebook Duet 3
PRODUCT_MANUFACTURER := Lenovo
PRODUCT_CHARACTERISTICS := tablet,nosdcard
