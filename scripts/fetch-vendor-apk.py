#!/usr/bin/env python3
"""Download/extract the vendor OpenWrt 25.x x86_64 APK from the vendor zip.

The archive is treated as untrusted data: only the selected entry is read
from the zip and written under its basename in --out-dir.
"""

from __future__ import annotations

import argparse
import os
import re
import shutil
import sys
import time
import urllib.request
import zipfile
from pathlib import Path

APK_RE = re.compile(r"(^|/)lmygfbapp-openwrt-speed-25\.\d+-[^/]+\.apk$")
ARM_RE = re.compile(r"-(?:arm64|armv7|armhf|arm|aarch64)\.apk$")


def die(message: str) -> None:
    print(f"error: {message}", file=sys.stderr)
    sys.exit(1)


def info(message: str) -> None:
    print(f"==> {message}")


def download(url: str, dest: Path) -> None:
    info(f"downloading {url}")
    req = urllib.request.Request(url, headers={"User-Agent": "nix-lmproxy-release/1.0"})
    for attempt in range(1, 4):
        try:
            with urllib.request.urlopen(req, timeout=60) as resp, dest.open("wb") as f:
                shutil.copyfileobj(resp, f, length=1024 * 1024)
            break
        except OSError as exc:
            if attempt == 3:
                raise
            print(f"warning: download failed ({exc}); retrying...", file=sys.stderr)
            time.sleep(5)
    size = dest.stat().st_size
    info(f"downloaded {dest} ({size / 1024 / 1024:.1f} MiB)")


def extract(zip_path: Path, out_dir: Path, github_output: str | None) -> Path:
    with zipfile.ZipFile(zip_path) as z:
        names = [n for n in z.namelist() if not n.endswith("/")]
        print("Archive entries:")
        for n in names:
            print("  " + n)

        # OpenWrt 25.x APK without an ARM suffix is the x86_64 build.
        candidates = [
            n for n in names if APK_RE.search(n) and not ARM_RE.search(n)
        ]
        if len(candidates) != 1:
            die(f"expected exactly one OpenWrt 25.x x86 APK, found: {candidates!r}")

        entry = candidates[0]
        basename = entry.rsplit("/", 1)[-1]
        target = out_dir / basename
        with z.open(entry) as src, target.open("wb") as dst:
            shutil.copyfileobj(src, dst, length=1024 * 1024)

    print(f"Selected: {entry}")
    print(f"Extracted: {target}")
    if github_output:
        with open(github_output, "a", encoding="utf-8") as f:
            f.write(f"path={target}\n")
            f.write(f"name={basename}\n")
    return target


def main() -> None:
    parser = argparse.ArgumentParser(
        description="Download or reuse the vendor zip and extract the OpenWrt 25.x x86 APK.",
    )
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--url", help="vendor archive download URL")
    source.add_argument("--zip", type=Path, help="existing vendor zip archive")
    parser.add_argument(
        "--out-dir",
        type=Path,
        help="directory for the downloaded zip and extracted APK "
        "(default: <repo>/.vendor)",
    )
    parser.add_argument(
        "--github-output",
        default=os.environ.get("GITHUB_OUTPUT") or None,
        help="append path= and name= to FILE (default: $GITHUB_OUTPUT)",
    )
    args = parser.parse_args()

    default_out_dir = Path(__file__).resolve().parent.parent / ".vendor"
    out_dir: Path = args.out_dir or default_out_dir
    out_dir.mkdir(parents=True, exist_ok=True)

    if args.url:
        zip_path = out_dir / "vendor.zip"
        download(args.url, zip_path)
    else:
        zip_path = args.zip
        if not zip_path.is_file():
            die(f"vendor zip not found: {zip_path}")

    extract(zip_path, out_dir, args.github_output)


if __name__ == "__main__":
    main()
