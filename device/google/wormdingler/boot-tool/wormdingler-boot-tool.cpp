// SPDX-License-Identifier: Apache-2.0

#include <fcntl.h>
#include <linux/fs.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <unistd.h>

#include <algorithm>
#include <climits>
#include <cerrno>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <iostream>
#include <string>
#include <vector>

#include <libfdt.h>

namespace {

constexpr size_t kVbootKeyBlockSizeOffset = 16;
constexpr size_t kVbootPreambleSizeOffset = 0;
constexpr size_t kVbootBodyDataSizeOffset = 88;
constexpr size_t kVbootMinimumHeader = 112;
constexpr size_t kBootPageSize = 4096;
constexpr size_t kBootV2HeaderSize = 1660;

struct VbootInfo {
    size_t body_offset;
    size_t body_size;
    uint64_t body_load_address;
    uint64_t bootloader_address;
    uint64_t bootloader_size;
};

struct BootParts {
    std::vector<uint8_t> kernel;
    std::vector<uint8_t> ramdisk;
    std::vector<uint8_t> dtb;
    uint32_t page_size;
    uint32_t header_version;
    size_t image_size;
};

uint32_t ReadLe32(const uint8_t* p) {
    return static_cast<uint32_t>(p[0]) |
           (static_cast<uint32_t>(p[1]) << 8) |
           (static_cast<uint32_t>(p[2]) << 16) |
           (static_cast<uint32_t>(p[3]) << 24);
}

uint64_t ReadLe64(const uint8_t* p) {
    uint64_t result = 0;
    for (size_t i = 0; i < 8; ++i) {
        result |= static_cast<uint64_t>(p[i]) << (8 * i);
    }
    return result;
}

void WriteLe32(uint8_t* p, uint32_t value) {
    for (size_t i = 0; i < 4; ++i) {
        p[i] = static_cast<uint8_t>(value >> (8 * i));
    }
}

void WriteLe64(uint8_t* p, uint64_t value) {
    for (size_t i = 0; i < 8; ++i) {
        p[i] = static_cast<uint8_t>(value >> (8 * i));
    }
}

size_t Align(size_t value, size_t alignment) {
    return (value + alignment - 1) / alignment * alignment;
}

bool ReadFile(const std::string& path, std::vector<uint8_t>* data) {
    const int fd = open(path.c_str(), O_RDONLY | O_CLOEXEC);
    if (fd < 0) {
        std::perror(path.c_str());
        return false;
    }
    struct stat st {};
    if (fstat(fd, &st) != 0) {
        std::perror(path.c_str());
        close(fd);
        return false;
    }
    uint64_t size = static_cast<uint64_t>(st.st_size);
    if (S_ISBLK(st.st_mode) && ioctl(fd, BLKGETSIZE64, &size) != 0) {
        std::perror("BLKGETSIZE64");
        close(fd);
        return false;
    }
    if (size == 0 || size > static_cast<uint64_t>(SIZE_MAX)) {
        std::fprintf(stderr, "Cannot determine a usable size for %s\n", path.c_str());
        close(fd);
        return false;
    }
    data->resize(static_cast<size_t>(size));
    size_t offset = 0;
    while (offset < data->size()) {
        const ssize_t count = read(fd, data->data() + offset, data->size() - offset);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) {
            if (count == 0) {
                std::fprintf(stderr, "Short read of %s\n", path.c_str());
            } else {
                std::perror(path.c_str());
            }
            close(fd);
            data->clear();
            return false;
        }
        offset += static_cast<size_t>(count);
    }
    if (close(fd) != 0) {
        std::perror(path.c_str());
        return false;
    }
    return true;
}

bool WriteFile(const std::string& path, const std::vector<uint8_t>& data) {
    std::ofstream output(path, std::ios::binary | std::ios::trunc);
    if (!output) {
        std::perror(path.c_str());
        return false;
    }
    if (!data.empty()) {
        output.write(reinterpret_cast<const char*>(data.data()), data.size());
    }
    if (!output) {
        std::fprintf(stderr, "Cannot write %s\n", path.c_str());
        return false;
    }
    return true;
}

bool ParseVboot(const std::vector<uint8_t>& image, VbootInfo* info) {
    if (image.size() < kVbootMinimumHeader ||
        std::memcmp(image.data(), "CHROMEOS", 8) != 0) {
        std::fprintf(stderr, "Input is not a ChromeOS kernel partition\n");
        return false;
    }
    const uint64_t key_size = ReadLe64(image.data() + kVbootKeyBlockSizeOffset);
    if (key_size < kVbootMinimumHeader || key_size > image.size() ||
        kVbootMinimumHeader > image.size() - key_size) {
        std::fprintf(stderr, "Invalid ChromeOS key block size\n");
        return false;
    }
    const uint8_t* preamble = image.data() + key_size;
    const uint64_t preamble_size = ReadLe64(preamble + kVbootPreambleSizeOffset);
    const uint64_t body_size = ReadLe64(preamble + kVbootBodyDataSizeOffset);
    const uint64_t body_load_address = ReadLe64(preamble + 48);
    const uint64_t bootloader_address = ReadLe64(preamble + 56);
    const uint64_t bootloader_size = ReadLe64(preamble + 64);
    if (preamble_size < 116 || preamble_size > image.size() - key_size ||
        body_size == 0 || bootloader_size == 0) {
        std::fprintf(stderr, "Invalid ChromeOS body range\n");
        return false;
    }
    const uint64_t body_offset = key_size + preamble_size;
    if (body_size > image.size() - body_offset) {
        std::fprintf(stderr, "Invalid ChromeOS body range\n");
        return false;
    }
    if (bootloader_address < body_load_address ||
        bootloader_address - body_load_address > body_size ||
        bootloader_size > body_size - (bootloader_address - body_load_address)) {
        std::fprintf(stderr, "Invalid ChromeOS bootloader range\n");
        return false;
    }
    info->body_offset = static_cast<size_t>(body_offset);
    info->body_size = static_cast<size_t>(body_size);
    info->body_load_address = body_load_address;
    info->bootloader_address = bootloader_address;
    info->bootloader_size = bootloader_size;
    return true;
}

bool ReadVbootConfig(const std::vector<uint8_t>& image, const VbootInfo& info,
                     std::vector<uint8_t>* config) {
    constexpr size_t kChromeOsConfigSize = 4096;
    constexpr size_t kChromeOsParamsSize = 4096;
    const uint64_t bootloader_offset = info.bootloader_address - info.body_load_address;
    if (bootloader_offset < kChromeOsConfigSize + kChromeOsParamsSize) {
        std::fprintf(stderr, "ChromeOS body has no config area\n");
        return false;
    }
    const size_t config_offset = info.body_offset + static_cast<size_t>(bootloader_offset) -
                                 kChromeOsConfigSize - kChromeOsParamsSize;
    if (config_offset > image.size() || kChromeOsConfigSize > image.size() - config_offset) {
        std::fprintf(stderr, "ChromeOS config area is outside the input\n");
        return false;
    }
    config->assign(image.begin() + config_offset,
                   image.begin() + config_offset + kChromeOsConfigSize);
    return true;
}

bool CheckVbootConfig(const std::string& source, const std::string& output) {
    std::vector<uint8_t> source_image;
    std::vector<uint8_t> output_image;
    VbootInfo source_info{};
    VbootInfo output_info{};
    if (!ReadFile(source, &source_image) || !ReadFile(output, &output_image) ||
        !ParseVboot(source_image, &source_info) || !ParseVboot(output_image, &output_info)) {
        return false;
    }
    std::vector<uint8_t> source_config;
    std::vector<uint8_t> output_config;
    if (!ReadVbootConfig(source_image, source_info, &source_config) ||
        !ReadVbootConfig(output_image, output_info, &output_config)) {
        return false;
    }
    if (source_config != output_config) {
        std::fprintf(stderr,
                     "Generated KERN-A does not preserve the ChromeOS vboot config\n");
        return false;
    }
    const auto first_zero = std::find(source_config.begin(), source_config.end(), 0);
    if (first_zero == source_config.begin()) {
        std::fprintf(stderr, "Source KERN-A has an empty ChromeOS vboot config\n");
        return false;
    }
    std::printf("ChromeOS vboot config preserved (%zu bytes)\n",
                static_cast<size_t>(first_zero - source_config.begin()));
    return true;
}

const void* FitData(const void* fit, const char* path, int* length) {
    const int node = fdt_path_offset(fit, path);
    if (node < 0) {
        std::fprintf(stderr, "FIT node is missing: %s\n", path);
        return nullptr;
    }
    return fdt_getprop(fit, node, "data", length);
}

uint32_t Crc32(const uint8_t* data, size_t length) {
    uint32_t crc = 0xffffffffU;
    for (size_t i = 0; i < length; ++i) {
        crc ^= data[i];
        for (int bit = 0; bit < 8; ++bit) {
            crc = (crc >> 1) ^ (0xedb88320U & (0U - (crc & 1U)));
        }
    }
    return ~crc;
}

bool UpdateFitHash(void* fit, int image_node, const uint8_t* data, size_t length) {
    for (int hash = fdt_first_subnode(fit, image_node); hash >= 0;
         hash = fdt_next_subnode(fit, hash)) {
        const char* name = fdt_get_name(fit, hash, nullptr);
        if (name == nullptr || std::strncmp(name, "hash", 4) != 0) {
            continue;
        }
        int algo_len = 0;
        const char* algo = static_cast<const char*>(fdt_getprop(fit, hash, "algo", &algo_len));
        if (algo == nullptr || algo_len <= 0 || std::strcmp(algo, "crc32") != 0) {
            std::fprintf(stderr, "Unsupported FIT hash algorithm in %s\n", name);
            return false;
        }
        uint8_t value[4];
        const uint32_t crc = Crc32(data, length);
        value[0] = static_cast<uint8_t>(crc >> 24);
        value[1] = static_cast<uint8_t>(crc >> 16);
        value[2] = static_cast<uint8_t>(crc >> 8);
        value[3] = static_cast<uint8_t>(crc);
        if (fdt_setprop(fit, hash, "value", value, sizeof(value)) != 0) {
            return false;
        }
    }
    return true;
}

bool SetFitData(void* fit, const char* path, const std::vector<uint8_t>& data) {
    const int node = fdt_path_offset(fit, path);
    if (node < 0) {
        std::fprintf(stderr, "FIT node is missing: %s\n", path);
        return false;
    }
    if (data.size() > static_cast<size_t>(INT_MAX) ||
        fdt_setprop(fit, node, "data", data.data(), static_cast<int>(data.size())) != 0) {
        std::fprintf(stderr, "FIT has no space for %s\n", path);
        return false;
    }
    return UpdateFitHash(fit, node, data.data(), data.size());
}

bool ReadFit(const std::vector<uint8_t>& kpart, const VbootInfo& info,
             std::vector<uint8_t>* fit) {
    const uint8_t* body = kpart.data() + info.body_offset;
    if (info.body_size < sizeof(uint32_t) || fdt_check_header(body) != 0) {
        std::fprintf(stderr, "ChromeOS body is not a FIT image\n");
        return false;
    }
    const int total = fdt_totalsize(body);
    if (total <= 0 || static_cast<size_t>(total) > info.body_size) {
        std::fprintf(stderr, "Invalid FIT size\n");
        return false;
    }
    fit->resize(static_cast<size_t>(total));
    std::memcpy(fit->data(), body, fit->size());
    return true;
}

bool ReplaceFit(const std::vector<uint8_t>& kpart, const VbootInfo& info,
                const std::vector<uint8_t>& kernel, const std::vector<uint8_t>& ramdisk,
                const std::vector<uint8_t>& dtb, std::vector<uint8_t>* unsigned_kpart) {
    std::vector<uint8_t> old_fit;
    if (!ReadFit(kpart, info, &old_fit)) {
        return false;
    }
    const size_t old_total = old_fit.size();
    const size_t available = kpart.size() - info.body_offset;
    if (kernel.size() > available || ramdisk.size() > available - kernel.size() ||
        dtb.size() > available - kernel.size() - ramdisk.size()) {
        std::fprintf(stderr, "KERN-A does not have enough room for the rebuilt FIT\n");
        return false;
    }
    const size_t extra = kernel.size() + ramdisk.size() + dtb.size();
    constexpr size_t kSlack = 1024 * 1024;
    const size_t desired = (old_total <= available && extra <= available - old_total &&
                            kSlack <= available - old_total - extra)
                                   ? old_total + extra + kSlack
                                   : available;
    const size_t capacity = std::min(available, std::max<size_t>(64 * 1024 * 1024, desired));
    if (capacity < old_total || capacity < extra) {
        std::fprintf(stderr, "KERN-A does not have enough room for the rebuilt FIT\n");
        return false;
    }
    std::vector<uint8_t> fit(capacity, 0);
    const int open_result = fdt_open_into(old_fit.data(), fit.data(), static_cast<int>(fit.size()));
    if (open_result != 0) {
        std::fprintf(stderr, "Cannot expand FIT: %s\n", fdt_strerror(open_result));
        return false;
    }
    if (!SetFitData(fit.data(), "/images/kernel", kernel) ||
        !SetFitData(fit.data(), "/images/ramdisk", ramdisk) ||
        !SetFitData(fit.data(), "/images/fdt", dtb)) {
        return false;
    }
    const int pack_result = fdt_pack(fit.data());
    if (pack_result != 0) {
        std::fprintf(stderr, "Cannot pack FIT: %s\n", fdt_strerror(pack_result));
        return false;
    }
    const size_t new_total = static_cast<size_t>(fdt_totalsize(fit.data()));
    // magiskboot sign-chromeos expects the raw kernel body. It creates the
    // ChromeOS keyblock and preamble around this FIT payload itself.
    unsigned_kpart->assign(fit.begin(), fit.begin() + new_total);
    std::printf("Rebuilt FIT size: %zu bytes\n", new_total);
    return true;
}

bool ParseBootImage(const std::vector<uint8_t>& image, BootParts* parts) {
    if (image.size() < kBootPageSize || std::memcmp(image.data(), "ANDROID!", 8) != 0) {
        std::fprintf(stderr, "Input is not an Android boot image\n");
        return false;
    }
    const uint32_t kernel_size = ReadLe32(image.data() + 8);
    const uint32_t ramdisk_size = ReadLe32(image.data() + 16);
    const uint32_t second_size = ReadLe32(image.data() + 24);
    const uint32_t page_size = ReadLe32(image.data() + 36);
    const uint32_t header_version = ReadLe32(image.data() + 40);
    if (page_size < 2048 || (page_size & (page_size - 1)) != 0 || header_version > 2) {
        std::fprintf(stderr, "Unsupported Android boot header\n");
        return false;
    }
    size_t offset = page_size;
    const auto read_part = [&](size_t size, std::vector<uint8_t>* out) -> bool {
        if (offset > image.size() || size > image.size() - offset) {
            return false;
        }
        out->assign(image.begin() + offset, image.begin() + offset + size);
        offset += Align(size, page_size);
        return true;
    };
    if (!read_part(kernel_size, &parts->kernel) ||
        !read_part(ramdisk_size, &parts->ramdisk)) {
        std::fprintf(stderr, "Android boot payload is truncated\n");
        return false;
    }
    std::vector<uint8_t> ignored;
    if (!read_part(second_size, &ignored)) {
        std::fprintf(stderr, "Android boot second stage is truncated\n");
        return false;
    }
    if (header_version >= 1) {
        const uint32_t recovery_size = ReadLe32(image.data() + 1632);
        if (!read_part(recovery_size, &ignored)) {
            std::fprintf(stderr, "Android boot recovery DTBO is truncated\n");
            return false;
        }
    }
    if (header_version >= 2) {
        const uint32_t dtb_size = ReadLe32(image.data() + 1648);
        if (!read_part(dtb_size, &parts->dtb)) {
            std::fprintf(stderr, "Android boot DTB is truncated\n");
            return false;
        }
    }
    parts->page_size = page_size;
    parts->header_version = header_version;
    parts->image_size = offset;
    return true;
}

bool BuildBootImage(const std::vector<uint8_t>& kernel, const std::vector<uint8_t>& ramdisk,
                    const std::vector<uint8_t>& dtb, std::vector<uint8_t>* image) {
    if (kernel.empty() || ramdisk.empty() || dtb.empty()) {
        std::fprintf(stderr, "Kernel, ramdisk and DTB must be nonempty\n");
        return false;
    }
    const size_t page = kBootPageSize;
    std::vector<uint8_t> header(page, 0);
    std::memcpy(header.data(), "ANDROID!", 8);
    WriteLe32(header.data() + 8, static_cast<uint32_t>(kernel.size()));
    WriteLe32(header.data() + 12, 0x10008000);
    WriteLe32(header.data() + 16, static_cast<uint32_t>(ramdisk.size()));
    WriteLe32(header.data() + 20, 0x11000000);
    WriteLe32(header.data() + 24, 0);
    WriteLe32(header.data() + 28, 0x10f00000);
    WriteLe32(header.data() + 32, 0x10000100);
    WriteLe32(header.data() + 36, page);
    WriteLe32(header.data() + 40, 2);
    std::memcpy(header.data() + 48, "wormdingler", 11);
    WriteLe32(header.data() + 1644, kBootV2HeaderSize);
    WriteLe32(header.data() + 1648, static_cast<uint32_t>(dtb.size()));
    WriteLe64(header.data() + 1652, 0x11f00000);
    image->clear();
    image->insert(image->end(), header.begin(), header.end());
    const auto append = [&](const std::vector<uint8_t>& part) {
        image->insert(image->end(), part.begin(), part.end());
        image->resize(Align(image->size(), page), 0);
    };
    append(kernel);
    append(ramdisk);
    append(dtb);
    return true;
}

bool MakeAndroidBoot(const std::vector<uint8_t>& source, const std::string& output_dir) {
    BootParts parts;
    if (!ParseBootImage(source, &parts)) return false;
    if (mkdir(output_dir.c_str(), 0755) != 0 && errno != EEXIST) {
        std::perror(output_dir.c_str());
        return false;
    }
    std::vector<uint8_t> boot(source.begin(), source.begin() + parts.image_size);
    const std::string output = output_dir + "/boot.img";
    if (!WriteFile(output, boot)) return false;
    std::printf("Copied Android second-stage boot image: %s\n", output.c_str());
    std::printf("Android boot image size: %zu bytes\n", boot.size());
    return true;
}

bool MakeLegacyBoot(const std::string& input, const std::string& output_dir) {
    std::vector<uint8_t> kpart;
    VbootInfo info{};
    if (!ReadFile(input, &kpart) || !ParseVboot(kpart, &info)) {
        return false;
    }
    std::vector<uint8_t> fit;
    if (!ReadFit(kpart, info, &fit)) {
        return false;
    }
    if (mkdir(output_dir.c_str(), 0755) != 0 && errno != EEXIST) {
        std::perror(output_dir.c_str());
        return false;
    }
    std::vector<uint8_t> kernel;
    std::vector<uint8_t> ramdisk;
    std::vector<uint8_t> dtb;
    int length = 0;
    const void* data = FitData(fit.data(), "/images/kernel", &length);
    if (data == nullptr || length <= 0) return false;
    kernel.assign(static_cast<const uint8_t*>(data), static_cast<const uint8_t*>(data) + length);
    data = FitData(fit.data(), "/images/ramdisk", &length);
    if (data == nullptr || length <= 0) return false;
    ramdisk.assign(static_cast<const uint8_t*>(data), static_cast<const uint8_t*>(data) + length);
    data = FitData(fit.data(), "/images/fdt", &length);
    if (data == nullptr || length <= 0) return false;
    dtb.assign(static_cast<const uint8_t*>(data), static_cast<const uint8_t*>(data) + length);
    std::vector<uint8_t> boot;
    if (!BuildBootImage(kernel, ramdisk, dtb, &boot)) return false;
    const std::string output = output_dir + "/boot.img";
    if (!WriteFile(output, boot)) return false;
    if (!WriteFile(output_dir + "/kernel.itb", fit)) return false;
    std::printf("Created Magisk-compatible Android boot image: %s\n", output.c_str());
    std::printf("Original KERN-A body offset: 0x%zx\n", info.body_offset);
    return true;
}

bool MakeBoot(const std::string& input, const std::string& output_dir) {
    std::vector<uint8_t> source;
    if (!ReadFile(input, &source)) return false;
    if (source.size() >= 8 && std::memcmp(source.data(), "ANDROID!", 8) == 0) {
        return MakeAndroidBoot(source, output_dir);
    }
    return MakeLegacyBoot(input, output_dir);
}

bool MergeLegacyBoot(const std::string& source, const std::string& boot_path,
                     const std::string& output) {
    std::vector<uint8_t> kpart;
    std::vector<uint8_t> boot;
    VbootInfo info{};
    if (!ReadFile(source, &kpart) || !ReadFile(boot_path, &boot) ||
        !ParseVboot(kpart, &info)) {
        return false;
    }
    BootParts parts;
    if (!ParseBootImage(boot, &parts)) return false;
    std::vector<uint8_t> original_fit;
    if (!ReadFit(kpart, info, &original_fit)) return false;
    int length = 0;
    const void* original_kernel = FitData(original_fit.data(), "/images/kernel", &length);
    if (original_kernel == nullptr || length <= 0) return false;
    const auto* original_kernel_bytes = static_cast<const uint8_t*>(original_kernel);
    std::vector<uint8_t> kernel(original_kernel_bytes, original_kernel_bytes + length);
    if (kernel != parts.kernel) {
        const bool lz4_frame = parts.kernel.size() >= 4 &&
                               parts.kernel[0] == 0x04 && parts.kernel[1] == 0x22 &&
                               parts.kernel[2] == 0x4d && parts.kernel[3] == 0x18;
        const bool lz4_legacy = parts.kernel.size() >= 4 &&
                                parts.kernel[0] == 0x02 && parts.kernel[1] == 0x21 &&
                                parts.kernel[2] == 0x4c && parts.kernel[3] == 0x18;
        if (!lz4_frame && !lz4_legacy) {
            std::fprintf(stderr, "Patched kernel is not an LZ4 image; refusing to create an unbootable FIT\n");
            return false;
        }
        kernel = parts.kernel;
    }
    if (parts.ramdisk.size() < 2 || parts.ramdisk[0] != 0x1f || parts.ramdisk[1] != 0x8b) {
        std::fprintf(stderr, "Patched ramdisk is not gzip compressed\n");
        return false;
    }
    std::vector<uint8_t> unsigned_kpart;
    if (!ReplaceFit(kpart, info, kernel, parts.ramdisk, parts.dtb, &unsigned_kpart)) {
        return false;
    }
    return WriteFile(output, unsigned_kpart);
}

bool MergeAndroidBoot(const std::vector<uint8_t>& source, const std::vector<uint8_t>& patched,
                      const std::string& output) {
    BootParts original_parts;
    BootParts patched_parts;
    if (!ParseBootImage(source, &original_parts) || !ParseBootImage(patched, &patched_parts)) {
        return false;
    }
    if (original_parts.kernel != patched_parts.kernel || original_parts.dtb != patched_parts.dtb) {
        std::fprintf(stderr, "Patched Android boot changed the kernel or DTB; refusing to replace android_boot\n");
        return false;
    }
    if (patched_parts.image_size > source.size()) {
        std::fprintf(stderr, "Patched Android boot image exceeds the android_boot partition\n");
        return false;
    }
    std::vector<uint8_t> result(patched.begin(), patched.begin() + patched_parts.image_size);
    result.resize(source.size(), 0);
    return WriteFile(output, result);
}

bool MergeBoot(const std::string& source, const std::string& boot_path,
               const std::string& output) {
    std::vector<uint8_t> source_image;
    std::vector<uint8_t> patched_image;
    if (!ReadFile(source, &source_image) || !ReadFile(boot_path, &patched_image)) {
        return false;
    }
    if (source_image.size() >= 8 && std::memcmp(source_image.data(), "ANDROID!", 8) == 0) {
        return MergeAndroidBoot(source_image, patched_image, output);
    }
    return MergeLegacyBoot(source, boot_path, output);
}

void Usage(const char* program) {
    std::fprintf(stderr,
                 "Usage: %s extract KERN-A OUTPUT_DIR\n"
                 "       %s merge SOURCE_BOOT PATCHED_BOOT OUTPUT_BOOT\n"
                 "       %s check-config SOURCE_KERN-A OUTPUT_KERN-A\n",
                 program, program, program);
}

}  // namespace

int main(int argc, char** argv) {
    if (argc == 4 && std::strcmp(argv[1], "extract") == 0) {
        return MakeBoot(argv[2], argv[3]) ? 0 : 1;
    }
    if (argc == 5 && std::strcmp(argv[1], "merge") == 0) {
        return MergeBoot(argv[2], argv[3], argv[4]) ? 0 : 1;
    }
    if (argc == 4 && std::strcmp(argv[1], "check-config") == 0) {
        return CheckVbootConfig(argv[2], argv[3]) ? 0 : 1;
    }
    Usage(argv[0]);
    return 2;
}
