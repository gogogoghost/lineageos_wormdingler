#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Pack and install a complete Wormdingler LineageOS disk on Linux."""

import argparse
import errno
import hashlib
import os
from pathlib import Path
import shutil
import stat
import struct
import subprocess
import tempfile
import zipfile


SECTOR = 512
MIB = 1024 ** 2
GIB = 1024 ** 3
ALIGN = 4 * MIB
CHUNK = 4 * MIB
FORMAT = b"wormdingler-disk-v1\n"
PARTITIONS = (
    ("KERN-A", "kernel", "kernel.bin"),
    ("android_boot", "data", "android_boot.img"),
    ("misc", "data", None),
    ("metadata", "data", "metadata.img"),
    ("super", "data", "super.img"),
    ("userdata", "data", "userdata.img"),
)


def run(*args, input_data=None):
    subprocess.run(args, input=input_data, check=True, stdout=subprocess.PIPE,
                   stderr=subprocess.STDOUT)


def checksum(source):
    source.seek(0)
    digest = hashlib.file_digest(source, "sha256").hexdigest()
    source.seek(0)
    return digest


def checksum_path(filename):
    return filename.with_name(filename.name + ".sha256")


def verify_checksum(source, filename):
    expected = checksum_path(filename).read_text().split()
    if not expected or expected[0] != checksum(source):
        raise ValueError(f"SHA-256 mismatch for {filename}")


def gpt_value(image, index, field):
    return subprocess.check_output(
        ["cgpt", "show", "-i", str(index), field, image], text=True
    ).strip()


def pack(image, output):
    with image.open("rb") as raw, tempfile.TemporaryDirectory(dir=output.parent) as temp:
        verify_checksum(raw, image)
        bundle = Path(temp) / "lineage.zip"
        with zipfile.ZipFile(bundle, "w", zipfile.ZIP_DEFLATED, compresslevel=3) as archive:
            archive.writestr("format.txt", FORMAT)
            for index, (label, _, name) in enumerate(PARTITIONS, start=1):
                if gpt_value(image, index, "-l") != label:
                    raise ValueError(f"Unexpected partition {index} in {image}")
                if name is None:
                    continue
                remaining = int(gpt_value(image, index, "-s")) * SECTOR
                raw.seek(int(gpt_value(image, index, "-b")) * SECTOR)
                with archive.open(name, "w", force_zip64=True) as member:
                    while remaining:
                        data = raw.read(min(remaining, CHUNK))
                        if not data:
                            raise ValueError(f"Truncated partition {label}")
                        member.write(data)
                        remaining -= len(data)
        with bundle.open("rb") as source:
            digest = checksum(source)
        sidecar = Path(temp) / "sha256"
        sidecar.write_text(f"{digest}  {output.name}\n")
        os.link(bundle, output)
        try:
            os.link(sidecar, checksum_path(output))
        except OSError:
            output.unlink()
            raise


def layout(archive, capacity):
    if capacity % SECTOR:
        raise ValueError("Target capacity must be a multiple of 512 bytes")
    filenames = ["format.txt", *(name for _, _, name in PARTITIONS if name)]
    if sorted(archive.namelist()) != sorted(filenames):
        raise ValueError("Unexpected files in the Wormdingler package")
    if archive.getinfo("format.txt").file_size != len(FORMAT) or archive.read("format.txt") != FORMAT:
        raise ValueError("Unsupported Wormdingler package format")

    offset = ALIGN
    result = []
    for label, kind, name in PARTITIONS:
        size = archive.getinfo(name).file_size if name else 16 * MIB
        if size <= 0 or size % ALIGN:
            raise ValueError(f"Invalid {label} image size")
        if label == "userdata":
            # Reserve the backup GPT and align the F2FS partition.
            end = (capacity - ALIGN) // ALIGN * ALIGN
            if end - offset < size:
                raise ValueError(f"Target needs at least {offset + size + ALIGN:,} bytes")
            size = end - offset
        result.append((label, kind, name, offset, size))
        offset += size
    return result


def write_at(fd, data, offset):
    remaining = memoryview(data)
    while remaining:
        written = os.pwrite(fd, remaining, offset)
        if not written:
            raise OSError("Short disk write")
        offset += written
        remaining = remaining[written:]


def copy_payload(source, fd, offset, size, sparse=False):
    while size:
        data = source.read(min(CHUNK, size))
        if not data:
            raise ValueError("Truncated image payload")
        if not sparse or data.count(0) != len(data):
            write_at(fd, data, offset)
        offset += len(data)
        size -= len(data)


def prepare_userdata(archive, name, size, work):
    data = work / "userdata.raw"
    original = archive.getinfo(name).file_size
    with data.open("w+b") as raw, archive.open(name) as source:
        copy_payload(source, raw.fileno(), 0, original, sparse=True)
        raw.truncate(size)
    if size != original:
        resizer = shutil.which("resize.f2fs") or "/usr/sbin/resize.f2fs"
        # Some f2fs-tools builds confirm resizing. This is a new temporary image.
        run(resizer, "-t", str(size // SECTOR), data, input_data=b"y\n")
    with data.open("rb") as raw:
        # Verify the F2FS magic, log_blocksize and block_count in its superblock.
        header = os.pread(raw.fileno(), 44, 1024)
        magic, = struct.unpack_from("<I", header, 0)
        log_blocksize, = struct.unpack_from("<I", header, 16)
        block_count, = struct.unpack_from("<Q", header, 36)
        if magic != 0xF2F52010 or log_blocksize != 12 or block_count * 4096 != size:
            raise ValueError("F2FS size does not match the userdata partition")
        # A fresh F2FS image only populates the metadata and initial files.
        # Copy the entire populated prefix, including its zero-filled holes.
        offset = 0
        while offset < size:
            try:
                allocated = os.lseek(raw.fileno(), offset, os.SEEK_DATA)
            except OSError as error:
                if error.errno == errno.ENXIO:
                    break
                raise
            offset = os.lseek(raw.fileno(), allocated, os.SEEK_HOLE)
    return data, offset


def prepare_gpt(capacity, partitions, work):
    gpt = work / "gpt.raw"
    with gpt.open("wb") as image:
        image.truncate(capacity)
    run("cgpt", "create", gpt)
    for index, (label, kind, _, offset, size) in enumerate(partitions, start=1):
        options = ("-P", "15", "-S", "1") if kind == "kernel" else ()
        run("cgpt", "add", "-i", str(index), "-b", str(offset // SECTOR), "-s",
            str(size // SECTOR), "-t", kind, "-l", label, *options, gpt)
    run("cgpt", "boot", "-p", "-i", "1", gpt)
    return gpt


def install(archive, fd, capacity, partitions, gpt, userdata, raw_file):
    if not raw_file:
        # Invalidate any old primary and backup GPT before replacing payloads.
        write_at(fd, bytes(ALIGN), 0)
        write_at(fd, bytes(ALIGN), capacity - ALIGN)
        os.fsync(fd)
    for label, _, name, offset, size in partitions:
        print(f"Writing {label}", flush=True)
        if label == "userdata":
            path, populated = userdata
            with path.open("rb") as source:
                copy_payload(source, fd, offset, populated, sparse=raw_file)
        elif name:
            with archive.open(name) as source:
                copy_payload(source, fd, offset, size, sparse=raw_file)
        elif not raw_file:
            for start in range(offset, offset + size, CHUNK):
                write_at(fd, bytes(CHUNK), start)
    os.fsync(fd)
    with gpt.open("rb") as header:
        write_at(fd, os.pread(header.fileno(), ALIGN, capacity - ALIGN), capacity - ALIGN)
        write_at(fd, os.pread(header.fileno(), ALIGN, 0), 0)
    os.fsync(fd)


def block_device(path):
    info = path.stat()
    if not stat.S_ISBLK(info.st_mode):
        raise ValueError(f"{path} must be a Linux block device")
    device = Path(f"/sys/dev/block/{os.major(info.st_rdev)}:{os.minor(info.st_rdev)}")
    # Only whole physical disks. This excludes partitions and virtual devices.
    if (device / "partition").exists() or not (device / "device").exists():
        raise ValueError(f"{path} must be a whole physical disk")
    if (device / "queue/logical_block_size").read_text().strip() != str(SECTOR):
        raise ValueError("Wormdingler requires 512-byte logical sectors")
    capacity = int((device / "size").read_text()) * SECTOR
    return info.st_rdev, capacity


def deploy(action, package, target, size_gib, temp_dir=None):
    raw_file = action == "image"
    if raw_file:
        capacity = size_gib * GIB
        if target.exists():
            raise FileExistsError(target)
    else:
        device_id, capacity = block_device(target)

    with package.open("rb") as source:
        if action != "plan":
            verify_checksum(source, package)
        with zipfile.ZipFile(source) as archive:
            partitions = layout(archive, capacity)
            print(f"{target} ({capacity:,} bytes, 512-byte sectors)", flush=True)
            for label, _, _, offset, size in partitions:
                print(f"  {label:<9} {size / GIB:8.2f} GiB  start {offset // SECTOR}", flush=True)
            if action == "plan":
                return
            with tempfile.TemporaryDirectory(prefix="wormdingler-install-", dir=temp_dir) as temp:
                work = Path(temp)
                _, _, userdata_name, _, userdata_size = partitions[-1]
                userdata = prepare_userdata(archive, userdata_name, userdata_size, work)
                gpt = prepare_gpt(capacity, partitions, work)
                flags = os.O_RDWR | os.O_EXCL
                if raw_file:
                    flags |= os.O_CREAT
                fd = os.open(target, flags, 0o644)
                try:
                    if raw_file:
                        os.ftruncate(fd, capacity)
                    elif os.fstat(fd).st_rdev != device_id or block_device(target)[1] != capacity:
                        raise ValueError("The target disk changed during preparation")
                    install(archive, fd, capacity, partitions, gpt, userdata, raw_file)
                except BaseException:
                    if raw_file:
                        target.unlink()
                    raise
                finally:
                    os.close(fd)
    print(f"Finished writing {target}", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="action", required=True)
    create = commands.add_parser("pack", help="compress a verified Wormdingler image")
    create.add_argument("source", type=Path)
    create.add_argument("output", type=Path)
    for command, help_text in (
        ("plan", "show the partition layout for a physical disk"),
        ("write", "overwrite a whole unmounted physical disk"),
        ("image", "write a new sparse disk image of a specific size"),
    ):
        options = commands.add_parser(command, help=help_text)
        options.add_argument("package", type=Path)
        options.add_argument("target", type=Path)
        options.add_argument("--temp-dir", type=Path, default=None,
                             help="directory for temporary deployment files")
        if command == "image":
            options.add_argument("--size-gib", required=True, type=int)
    args = parser.parse_args()
    try:
        if args.action == "pack":
            if args.output.exists() or checksum_path(args.output).exists():
                raise FileExistsError(args.output)
            pack(args.source, args.output)
        else:
            deploy(args.action, args.package, args.target, getattr(args, "size_gib", None),
                   args.temp_dir)
    except subprocess.CalledProcessError as error:
        detail = (error.output or b"").decode(errors="replace").strip()
        parser.exit(1, f"{error}\n{detail}\n")
    except KeyboardInterrupt:
        parser.exit(130, "Interrupted\n")
    except (OSError, ValueError, zipfile.BadZipFile) as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
