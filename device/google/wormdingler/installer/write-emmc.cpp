// SPDX-License-Identifier: Apache-2.0

#include <err.h>
#include <fcntl.h>
#include <linux/fs.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#include <sys/sysmacros.h>
#include <unistd.h>

#include <algorithm>
#include <array>
#include <cerrno>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <limits>
#include <memory>
#include <vector>

namespace {

constexpr uint64_t kSectorSize = 512;
constexpr uint64_t kAlignment = 4 * 1024 * 1024;
constexpr uint64_t kBootHeaderSize = 4096;
constexpr std::array<uint8_t, 4> kSuperGeometryMagic = {0x67, 0x44, 0x6c, 0x61};

struct Layout {
    uint64_t capacity;
    uint64_t kernel;
    uint64_t android_boot;
    uint64_t misc;
    uint64_t metadata;
    uint64_t super;
    uint64_t userdata;
};

struct Region {
    const char* name;
    int source;
    uint64_t source_offset;
    uint64_t target_offset;
    uint64_t size;
};

uint64_t ParseSectors(const char* value) {
    char* end;
    errno = 0;
    const auto sectors = strtoull(value, &end, 10);
    if (value[0] < '0' || value[0] > '9' || *end || errno ||
        sectors > std::numeric_limits<off_t>::max() / kSectorSize) {
        errx(1, "Invalid sector count: %s", value);
    }
    return sectors * kSectorSize;
}

int Open(const char* path, int flags) {
    const int fd = open(path, flags | O_CLOEXEC | O_NOFOLLOW);
    if (fd < 0) err(1, "Open %s", path);
    return fd;
}

uint64_t BlockSize(int fd, const char* path, dev_t* device_number) {
    struct stat info;
    int sector_size;
    uint64_t bytes;
    if (fstat(fd, &info) || !S_ISBLK(info.st_mode) || ioctl(fd, BLKSSZGET, &sector_size) ||
        ioctl(fd, BLKGETSIZE64, &bytes) || sector_size != kSectorSize) {
        errx(1, "%s is not a block device with 512-byte sectors", path);
    }
    *device_number = info.st_rdev;
    return bytes;
}

void CheckFileSize(int fd, uint64_t size, const char* name) {
    struct stat info;
    if (fstat(fd, &info) || !S_ISREG(info.st_mode) || static_cast<uint64_t>(info.st_size) != size) {
        errx(1, "Unexpected size for %s", name);
    }
}

void Read(int fd, uint8_t* data, size_t size, uint64_t offset, const char* name) {
    while (size) {
        const ssize_t count = pread(fd, data, size, offset);
        if (count < 0 && errno == EINTR) continue;
        if (count < 0) err(1, "Read %s", name);
        if (count == 0) errx(1, "Short read of %s", name);
        data += count;
        offset += count;
        size -= count;
    }
}

void Write(int fd, const uint8_t* data, size_t size, uint64_t offset, const char* name) {
    while (size) {
        const ssize_t count = pwrite(fd, data, size, offset);
        if (count < 0 && errno == EINTR) continue;
        if (count < 0) err(1, "Write %s", name);
        if (count == 0) errx(1, "Short write of %s", name);
        data += count;
        offset += count;
        size -= count;
    }
}

void Sync(int target) {
    if (fsync(target)) err(1, "Flush eMMC");
}

void SetDirectReadback(int target, int flags) {
    if (fcntl(target, F_SETFL, flags) == -1) err(1, "Set eMMC I/O flags");
}

void WriteDisk(int source, int target, int gpt, int metadata, int zero, const Layout& l,
               bool upgrade) {
    const uint64_t tail = l.capacity - kAlignment;
    const Region super{"super", source, l.super, l.super, l.userdata - l.super};
    const std::array payloads = {
        Region{"KERN-A", source, l.kernel, l.kernel, l.android_boot - l.kernel},
        Region{"android_boot", source, l.android_boot, l.android_boot, l.misc - l.android_boot},
        Region{"misc", zero, 0, l.misc, l.metadata - l.misc},
        Region{"metadata", metadata, 0, l.metadata, l.super - l.metadata},
        super,
        // An erased header triggers fstab's formattable path. vold creates encrypted F2FS on boot.
        Region{"userdata header", zero, 0, l.userdata, kAlignment},
    };
    const Region backup{"backup GPT", gpt, tail, tail, kAlignment};
    const Region primary{"primary GPT", gpt, 0, 0, kAlignment};
    std::vector<uint8_t> expected(kAlignment);
    std::unique_ptr<uint8_t, decltype(&std::free)> actual(
            static_cast<uint8_t*>(std::aligned_alloc(4096, kAlignment)), &std::free);
    if (!actual) err(1, "Allocate aligned eMMC readback buffer");
    const int target_flags = fcntl(target, F_GETFL);
    if (target_flags == -1) err(1, "Read eMMC I/O flags");

    const auto transfer = [&](const Region& region, bool verify) {
        printf("%s %s\n", verify ? "Verifying" : "Writing", region.name);
        for (uint64_t pos = 0; pos < region.size; pos += kAlignment) {
            const auto size = std::min(kAlignment, region.size - pos);
            Read(region.source, expected.data(), size, region.source_offset + pos, region.name);
            if (verify) {
                Read(target, actual.get(), size, region.target_offset + pos, region.name);
                if (memcmp(expected.data(), actual.get(), size)) {
                    errx(1, "Readback mismatch in %s at byte %llu", region.name,
                         static_cast<unsigned long long>(pos));
                }
            } else {
                Write(target, expected.data(), size, region.target_offset + pos, region.name);
            }
        }
    };

    // Confirm aligned direct reads work before modifying the target.
    SetDirectReadback(target, target_flags | O_DIRECT);
    Read(target, actual.get(), 4096, 0, "eMMC direct readback probe");
    SetDirectReadback(target, target_flags);

    if (upgrade) {
        std::array<uint8_t, 2> metadata_magic;
        Read(target, metadata_magic.data(), metadata_magic.size(), l.metadata + 1024 + 56,
             "eMMC metadata ext4 superblock");
        if (metadata_magic != std::array<uint8_t, 2>{0x53, 0xef}) {
            errx(1, "The existing eMMC metadata filesystem is not ext4. Upgrade aborted.");
        }

        const auto write_and_verify = [&](const Region& region) {
            transfer(region, false);
            Sync(target);
            SetDirectReadback(target, target_flags | O_DIRECT);
            transfer(region, true);
            SetDirectReadback(target, target_flags);
        };
        // Publish the signed header last. After interruption, repeat the upgrade from USB.
        write_and_verify({"KERN-A boot marker", zero, 0, l.kernel, kBootHeaderSize});
        write_and_verify({"android_boot", source, l.android_boot, l.android_boot,
                          l.misc - l.android_boot});
        write_and_verify(super);
        write_and_verify({"KERN-A signed payload", source, l.kernel + kBootHeaderSize,
                          l.kernel + kBootHeaderSize, l.android_boot - l.kernel - kBootHeaderSize});
        write_and_verify({"KERN-A signed header", source, l.kernel, l.kernel, kBootHeaderSize});
        return;
    }

    // Remove the old bootable GPT before replacing payloads. Publish the new one after readback.
    transfer({"old primary GPT", zero, 0, 0, kAlignment}, false);
    transfer({"old backup GPT", zero, 0, tail, kAlignment}, false);
    Sync(target);
    for (const auto& region : payloads) transfer(region, false);
    Sync(target);
    SetDirectReadback(target, target_flags | O_DIRECT);
    for (const auto& region : payloads) transfer(region, true);
    SetDirectReadback(target, target_flags);
    transfer(backup, false);
    Sync(target);
    transfer(primary, false);
    Sync(target);
    SetDirectReadback(target, target_flags | O_DIRECT);
    transfer(backup, true);
    transfer(primary, true);
}

}  // namespace

int main(int argc, char** argv) {
    const bool upgrade = argc == 11 && !strcmp(argv[1], "--upgrade");
    if ((!upgrade && argc != 12) || geteuid() != 0) {
        errx(1, "Run wormdingler-install-emmc as root.");
    }
    setvbuf(stdout, nullptr, _IOLBF, 0);
    const char* source_path = argv[upgrade ? 2 : 1];
    const char* target_path = argv[upgrade ? 3 : 2];
    const auto sectors = argv + (upgrade ? 4 : 5);
    const Layout layout{ParseSectors(sectors[0]), ParseSectors(sectors[1]), ParseSectors(sectors[2]),
                        ParseSectors(sectors[3]), ParseSectors(sectors[4]), ParseSectors(sectors[5]),
                        ParseSectors(sectors[6])};
    if (layout.kernel != kAlignment || layout.android_boot <= layout.kernel ||
        layout.misc <= layout.android_boot ||
        layout.metadata <= layout.misc || layout.super <= layout.metadata ||
        layout.userdata <= layout.super || layout.capacity <= layout.userdata ||
        layout.capacity - layout.userdata < 2 * kAlignment ||
        layout.android_boot % kAlignment || layout.capacity % 4096 ||
        layout.misc % kAlignment || layout.metadata % kAlignment ||
        layout.super % kAlignment || layout.userdata % kAlignment) {
        errx(1, "Invalid partition layout");
    }

    const int source = Open(source_path, O_RDONLY);
    dev_t source_device;
    const auto source_size = BlockSize(source, source_path, &source_device);
    if (source_size <= layout.userdata) errx(1, "Source disk is too small");
    uint8_t magic[8];
    Read(source, magic, sizeof(magic), layout.kernel, "KERN-A header");
    if (memcmp(magic, "CHROMEOS", sizeof(magic))) errx(1, "KERN-A lacks a ChromeOS keyblock");
    Read(source, magic, sizeof(magic), layout.android_boot, "android_boot header");
    if (memcmp(magic, "ANDROID!", sizeof(magic))) {
        errx(1, "android_boot lacks a standard Android boot header");
    }
    if (upgrade) {
        std::array<uint8_t, kSuperGeometryMagic.size()> geometry;
        Read(source, geometry.data(), geometry.size(), layout.super + 4096, "USB super geometry");
        if (geometry != kSuperGeometryMagic) errx(1, "Invalid USB super geometry");
    }
    const int zero = Open("/dev/zero", O_RDONLY);

    // Linux excludes mounted or claimed partitions and competing installers on this whole disk.
    const int target = Open(target_path, O_RDWR | O_EXCL);
    dev_t target_device;
    if (BlockSize(target, target_path, &target_device) != layout.capacity ||
        target_device == source_device) {
        errx(1, "The internal target changed during preparation");
    }
    char sysfs[64];
    snprintf(sysfs, sizeof(sysfs), "/sys/dev/block/%u:%u", major(target_device),
             minor(target_device));
    std::unique_ptr<char, decltype(&std::free)> path(realpath(sysfs, nullptr), &std::free);
    if (!path || !strstr(path.get(), "/7c4000.mmc/")) {
        errx(1, "The opened target is not on the internal eMMC controller");
    }
    int gpt = -1;
    int metadata = -1;
    if (!upgrade) {
        gpt = Open(argv[3], O_RDONLY);
        metadata = Open(argv[4], O_RDONLY);
        CheckFileSize(gpt, layout.capacity, "GPT image");
        CheckFileSize(metadata, layout.super - layout.metadata, "metadata image");
    }
    WriteDisk(source, target, gpt, metadata, zero, layout, upgrade);
    return 0;
}
