#!/usr/bin/env python3
"""Standalone smoke tests for the Moonshine build and image builder.

Run via `make test`, or directly:
    python3 tests/test_build.py build/stage1.bin build/stage2.bin
"""

import struct
import subprocess
import sys
import tempfile
from pathlib import Path

SECTOR = 512
STAGE2_SECTORS = 31
HEADER_LBA = 32
KERNEL_LBA = 33
MIN_IMAGE = 4 * 1024 * 1024

ROOT = Path(__file__).resolve().parent.parent
SECTOR_SIZE = 512


def check_stage_binaries(stage1: Path, stage2: Path) -> list[str]:
    failures: list[str] = []
    data1 = stage1.read_bytes()
    data2 = stage2.read_bytes()
    if len(data1) != SECTOR_SIZE:
        failures.append(f"stage1 size is {len(data1)}, expected {SECTOR_SIZE}")
    if data1[-2:] != b"\x55\xaa":
        failures.append("stage1 does not end in the 0x55AA boot signature")
    if not data2:
        failures.append("stage2 is empty")
    if len(data2) > STAGE2_SECTORS * SECTOR_SIZE:
        failures.append(f"stage2 is too large: {len(data2)} > {STAGE2_SECTORS * SECTOR_SIZE}")
    return failures


def check_image_builder(stage1: Path, stage2: Path) -> list[str]:
    failures: list[str] = []
    with tempfile.TemporaryDirectory(prefix="moonshine-test-") as tmp:
        tmpdir = Path(tmp)
        kernel = tmpdir / "kernel.bin"
        kernel.write_bytes(bytes((i * 7) & 0xFF for i in range(9000)))
        image = tmpdir / "disk.img"

        result = subprocess.run(
            [
                sys.executable,
                str(ROOT / "tools" / "mkimage.py"),
                "--stage1", str(stage1),
                "--stage2", str(stage2),
                "--kernel", str(kernel),
                "--output", str(image),
                "--entry", "0x100040",
            ],
            capture_output=True,
            text=True,
        )
        if result.returncode != 0:
            return [f"mkimage failed: {result.stderr.strip() or result.stdout.strip()}"]

        data = image.read_bytes()
        if len(data) < MIN_IMAGE:
            failures.append(f"image is only {len(data)} bytes, expected >= {MIN_IMAGE}")
        stage1_bytes = stage1.read_bytes()
        stage2_bytes = stage2.read_bytes()
        if data[:len(stage1_bytes)] != stage1_bytes:
            failures.append("stage1 is not at LBA 0")
        stage2_padded = stage2_bytes.ljust(STAGE2_SECTORS * SECTOR_SIZE, b"\x00")
        off = SECTOR
        if data[off:off + len(stage2_padded)] != stage2_padded:
            failures.append("stage2 is not padded at LBA 1..31")

        hdr_off = HEADER_LBA * SECTOR
        magic, version, size, load, entry, lba = struct.unpack_from("<4sIQQQQ", data, hdr_off)
        if magic != b"UCSK":
            failures.append(f"header magic is {magic!r}")
        if version != 1:
            failures.append(f"header version is {version}")
        if size != 9000:
            failures.append(f"header kernel size is {size}")
        if load != 0x100000:
            failures.append(f"header load address is 0x{load:x}")
        if entry != 0x100040:
            failures.append(f"header entry is 0x{entry:x}")
        if lba != KERNEL_LBA:
            failures.append(f"header kernel LBA is {lba}")

        kernel_off = KERNEL_LBA * SECTOR
        if data[kernel_off:kernel_off + 9000] != kernel.read_bytes():
            failures.append("kernel bytes are not at LBA 33")

        # Oversized kernels must be rejected by the builder.
        big = tmpdir / "big.bin"
        big.write_bytes(b"\x00" * (16 * 1024 * 1024 + 1))
        bad = subprocess.run(
            [
                sys.executable,
                str(ROOT / "tools" / "mkimage.py"),
                "--stage1", str(stage1),
                "--stage2", str(stage2),
                "--kernel", str(big),
                "--output", str(tmpdir / "bad.img"),
            ],
            capture_output=True,
            text=True,
        )
        if bad.returncode == 0:
            failures.append("mkimage accepted a kernel larger than 16 MiB")

    return failures


def main(argv: list[str]) -> int:
    stage1 = Path(argv[1]) if len(argv) > 1 else ROOT / "build" / "stage1.bin"
    stage2 = Path(argv[2]) if len(argv) > 2 else ROOT / "build" / "stage2.bin"
    if not stage1.exists() or not stage2.exists():
        print("test_build: missing stage binaries (run `make` first)", file=sys.stderr)
        return 1

    failures = check_stage_binaries(stage1, stage2)
    failures += check_image_builder(stage1, stage2)
    if failures:
        for failure in failures:
            print(f"[FAIL] {failure}")
        return 1
    print(f"[PASS] Moonshine stage1 ({stage1.stat().st_size} B) + stage2 ({stage2.stat().st_size} B) + image builder")
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv))
