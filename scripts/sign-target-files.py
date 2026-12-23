#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0

import argparse
import hashlib
import os
from pathlib import Path
import re
import shlex
import subprocess
import tempfile
from zipfile import ZipFile


PRESIGNED = {"PRESIGNED", "EXTERNAL"}


def metadata(archive, name):
    entries = []
    for line in archive.read(f"META/{name}.txt").decode().splitlines():
        if not line:
            continue
        item = {}
        for field in shlex.split(line):
            if "=" not in field:
                raise ValueError(f"Malformed META/{name}.txt field: {field!r}")
            key, value = field.split("=", 1)
            item[key] = value
        entries.append(item)
    return entries


def key_name(path):
    prefix = re.sub(r"[^a-zA-Z0-9._-]", "_", Path(path).stem)
    return f"{prefix}-{hashlib.sha256(path.encode()).hexdigest()[:12]}"


def gen_apk_key(base):
    cert = base.with_suffix(".x509.pem")
    pk8 = base.with_suffix(".pk8")
    if cert.exists() or pk8.exists():
        if not cert.is_file() or not pk8.is_file():
            raise ValueError(f"Incomplete key pair: {base}")
        return
    with tempfile.TemporaryDirectory(dir=base.parent) as temp:
        temp_path = Path(temp)
        private = temp_path / "key.pem"
        subprocess.run(["openssl", "req", "-new", "-x509", "-newkey", "rsa:2048",
                        "-sha256", "-nodes", "-days", "10000", "-subj",
                        f"/CN=Wormdingler {base.name}/O=Wormdingler LineageOS",
                        "-keyout", private, "-out", temp_path / "cert.pem"],
                       stderr=subprocess.DEVNULL, check=True)
        subprocess.run(["openssl", "pkcs8", "-topk8", "-nocrypt", "-in", private,
                        "-outform", "DER", "-out", temp_path / "key.pk8"], check=True)
        (temp_path / "key.pk8").rename(pk8)
        try:
            (temp_path / "cert.pem").rename(cert)
        except BaseException:
            pk8.unlink(missing_ok=True)
            raise


def gen_apex_key(original, path):
    if path.is_file():
        return
    public = subprocess.check_output(["openssl", "pkey", "-in", original, "-pubout"])
    details = subprocess.check_output(["openssl", "pkey", "-pubin", "-text", "-noout"],
                                      input=public).decode()
    match = re.search(r"Public-Key: \((\d+) bit\)", details)
    if match is None:
        raise ValueError(f"Cannot determine RSA key size for {original}")
    bits = match.group(1)
    with tempfile.TemporaryDirectory(dir=path.parent) as temp:
        temporary_key = Path(temp) / "key.pem"
        subprocess.run(["openssl", "genpkey", "-algorithm", "RSA", "-pkeyopt",
                        f"rsa_keygen_bits:{bits}", "-out", temporary_key],
                       stderr=subprocess.DEVNULL, check=True)
        temporary_key.rename(path)


def main():
    parser = argparse.ArgumentParser(description="Sign Android target files with persistent APK and APEX release keys.")
    parser.add_argument("tools", type=Path)
    parser.add_argument("keys", type=Path)
    parser.add_argument("unsigned", type=Path)
    parser.add_argument("signed", type=Path)
    args = parser.parse_args()
    os.umask(0o077)
    args.keys = args.keys.resolve()
    args.keys.mkdir(parents=True, exist_ok=True)
    for directory in ("apk", "apex"):
        (args.keys / directory).mkdir(exist_ok=True)
    with ZipFile(args.unsigned) as archive:
        apk_entries = metadata(archive, "apkcerts")
        apex_entries = metadata(archive, "apexkeys")
        misc_text = archive.read("META/misc_info.txt").decode()
        misc = dict(line.split("=", 1) for line in misc_text.splitlines() if "=" in line)
    default_dir = Path(misc["default_system_dev_certificate"]).parent
    mapped = {str(default_dir / name): args.keys / label for name, label in (
        ("devkey", "releasekey"), ("testkey", "releasekey"), ("platform", "platform"),
        ("shared", "shared"), ("media", "media"), ("networkstack", "networkstack"),
        ("bluetooth", "bluetooth"), ("sdk_sandbox", "sdk_sandbox"))}
    for key in sorted(set(mapped.values())):
        gen_apk_key(key)
    certs = {entry["certificate"] for entry in apk_entries}
    certs.update(entry["container_certificate"] for entry in apex_entries)
    sign_args = ["-o", "-d", str(args.keys)]
    for cert in sorted(certs - PRESIGNED):
        old = cert.removesuffix(".x509.pem")
        if old not in mapped:
            # Keep any existing shared signer relationship between APKs and APEX containers.
            new = args.keys / "apk" / key_name(old).replace(".", "_")
            gen_apk_key(new)
            mapped[old] = new
            sign_args.extend(("-k", f"{old}={new}"))
    for entry in apex_entries:
        original = entry["private_key"]
        if original in PRESIGNED or entry["container_certificate"] in PRESIGNED:
            continue
        new = args.keys / "apex" / f"{key_name(original)}.pem"
        gen_apex_key(original, new)
        container = mapped[entry["container_certificate"].removesuffix(".x509.pem")]
        sign_args.extend(("--extra_apex_payload_key", f"{entry['name']}={new}",
                          "--extra_apks", f"{entry['name']}={container}"))
    print(f"Signing {len(apk_entries)} APKs and {len(apex_entries)} APEX entries", flush=True)
    env = os.environ.copy()
    env["PATH"] = f"{args.tools.resolve()}:{env['PATH']}"
    with tempfile.TemporaryDirectory(prefix="apex-signing-input-") as temp:
        signing_input = args.unsigned
        if "avb_avbtool" not in misc:
            # APEX payloads need avbtool even when disk partitions use Depthcharge.
            directory = Path(temp)
            signing_input = directory / "target-files.zip"
            subprocess.run(["cp", "--reflink=auto", args.unsigned, signing_input], check=True)
            (directory / "META").mkdir()
            (directory / "META/misc_info.txt").write_text(
                misc_text.rstrip("\n") + f"\navb_avbtool={args.tools.resolve() / 'avbtool'}\n")
            subprocess.run(["zip", "-q", signing_input, "META/misc_info.txt"],
                           cwd=directory, check=True)
        result = subprocess.run([args.tools / "sign_target_files_apks", *sign_args,
                                 signing_input, args.signed], env=env)
        raise SystemExit(result.returncode)


if __name__ == "__main__":
    main()
