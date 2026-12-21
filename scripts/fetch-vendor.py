#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Install the pinned binary inputs used by the Wormdingler product."""

import argparse
import base64
import hashlib
import io
import json
from pathlib import Path
import subprocess
import tarfile
from tempfile import NamedTemporaryFile


ROOT = Path(__file__).resolve().parents[1]


def verify(data, expected, name):
    if hashlib.sha256(data).hexdigest() != expected:
        raise ValueError(f"SHA-256 mismatch for {name}")
    return data


def download(entry, cache):
    archive = cache / entry["archive"]
    if not archive.is_file():
        with NamedTemporaryFile(dir=cache) as partial:
            subprocess.run(["curl", "-fLsS", "--retry", "3", "--output", partial.name,
                            entry["url"]], check=True)
            data = partial.read()
            if "sha256" in entry:
                verify(data, entry["sha256"], entry["archive"])
            archive.write_bytes(data)
    if "sha256" in entry:
        verify(archive.read_bytes(), entry["sha256"], entry["archive"])
    return archive


def read_members(archive, entry):
    files = {}
    for destination, (member, digest) in entry["files"].items():
        source = archive.extractfile(member)
        if source is None:
            raise ValueError(f"Archive entry is not a file: {member}")
        with source:
            files[destination] = verify(source.read(), digest, member)
    return files


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("android_root", type=Path)
    parser.add_argument("--cache", required=True, type=Path)
    args = parser.parse_args()
    args.cache.mkdir(parents=True, exist_ok=True)
    entries = json.loads((ROOT / "vendor/dependencies.json").read_text())
    with tarfile.open(download(entries["trogdor"], args.cache)) as archive:
        payloads = read_members(archive, entries["trogdor"])
    deb = download(entries["regdb"], args.cache)
    contents = subprocess.check_output(["dpkg-deb", "--fsys-tarfile", deb])
    with tarfile.open(fileobj=io.BytesIO(contents)) as archive:
        payloads.update(read_members(archive, entries["regdb"]))
    magisk = entries["magisk"]
    payloads[magisk["destination"]] = download(magisk, args.cache).read_bytes()
    venus = entries["venus"]
    venus_data = base64.b64decode(download(venus, args.cache).read_bytes(), validate=True)
    payloads[venus["destination"]] = verify(venus_data, venus["payload_sha256"], venus["archive"])

    vendor = args.android_root / "vendor/google/wormdingler"
    for relative, data in payloads.items():
        target = vendor / relative
        target.parent.mkdir(parents=True, exist_ok=True)
        if target.is_file():
            current = target.read_bytes()
            if current == data:
                continue
            if relative != venus["destination"] or hashlib.sha256(current).hexdigest() != venus["previous_sha256"]:
                raise ValueError(f"Existing dependency differs from the pinned file: {target}")
        target.write_bytes(data)
    print(f"Verified {len(payloads)} pinned vendor files in {vendor}")


if __name__ == "__main__":
    main()
