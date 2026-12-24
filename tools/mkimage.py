#!/usr/bin/env python3
"""Build a bootable raw disk image for Moonshine.

Disk layout:
    LBA 0        Moonshine stage 1 (512-byte MBR, ends in 0x55AA)
    LBA 1..31    Moonshine stage 2 (padded to 31 sectors)
    LBA 32       image header (512 bytes, magic "UCSK")
    LBA 33...    raw kernel binary, padded to a sector boundary

The protocol is documented in docs/PROTOCOL.md and
include/moonshine/bootinfo.h.
"""

import argparse
import struct
import sys
from pathlib import Path

SECTOR = 512
STAGE2_LBA = 1
STAGE2_SECTORS = 31
HEADER_LBA = STAGE2_LBA + STAGE2_SECTORS
KERNEL_LBA = HEADER_LBA + 1
DEFAULT_MIN_SIZE = 4 * 1024 * 1024
MAX_KERNEL_SIZE = 16 * 1024 * 1024

IMAGE_MAGIC = b"UCSK"
IMAGE_VERSION = 1


def align_up(value: int, alignment: int) -> int:
    return (value + alignment - 1) // alignment * alignment


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--stage1", required=True, help="stage 1 binary (512 bytes)")
    parser.add_argument("--stage2", required=True, help="stage 2 binary")
    parser.add_argument("--kernel", required=True, help="kernel raw binary")
    parser.add_argument("--output", required=True, help="output disk image")
    parser.add_argument("--load-addr", type=lambda s: int(s, 0), default=0x100000,
                        help="kernel physical load address (default 0x100000)")
    parser.add_argument("--entry", type=lambda s: int(s, 0), default=None,
                        help="entry point written to the header (default: load address)")
    parser.add_argument("--min-size", type=lambda s: int(s, 0), default=DEFAULT_MIN_SIZE,
                        help="minimum disk image size in bytes")
    args = parser.parse_args()

    stage1 = Path(args.stage1).read_bytes()
    stage2 = Path(args.stage2).read_bytes()
    kernel = Path(args.kernel).read_bytes()

    if len(stage1) != SECTOR:
        sys.exit(f"stage1 must be exactly {SECTOR} bytes (got {len(stage1)})")
    if stage1[-2:] != b"\x55\xaa":
        sys.exit("stage1 is missing the 0xAA55 boot signature")
    if len(stage2) > STAGE2_SECTORS * SECTOR:
        sys.exit(f"stage2 too large: {len(stage2)} > {STAGE2_SECTORS * SECTOR} bytes")
    if not kernel:
        sys.exit("kernel image is empty")
    if len(kernel) > MAX_KERNEL_SIZE:
        sys.exit(f"kernel too large: {len(kernel)} > {MAX_KERNEL_SIZE} bytes")
    if args.load_addr != 0x100000:
        sys.exit("load address must be 0x100000 for the current stage 2")
    entry = args.load_addr if args.entry is None else args.entry
    if entry < args.load_addr or entry >= 0x100000000:
        sys.exit("entry point must be in the 32-bit range at or after the load address")

    # Image header (one sector). Fields at fixed offsets as read by stage 2:
    #   +0  magic "UCSK"
    #   +4  version (u32)
    #   +8  kernel size (u64)
    #   +16 load address (u64)
    #   +24 entry point (u64)
    #   +32 kernel LBA (u64)
    header = struct.pack(
        "<4sIQQQQ",
        IMAGE_MAGIC,
        IMAGE_VERSION,
        len(kernel),
        args.load_addr,
        entry,
        KERNEL_LBA,
    )
    header = header.ljust(SECTOR, b"\x00")

    image = bytearray()
    image += stage1
    image += stage2.ljust(STAGE2_SECTORS * SECTOR, b"\x00")
    image += header
    image += kernel
    image += b"\x00" * (align_up(len(image), SECTOR) - len(image))

    if len(image) < args.min_size:
        image += b"\x00" * (args.min_size - len(image))

    out = Path(args.output)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_bytes(image)

    print(f"image:    {out} ({len(image)} bytes)")
    print(f"stage1:   512 bytes @ LBA 0")
    print(f"stage2:   {len(stage2)} bytes @ LBA {STAGE2_LBA} (max {STAGE2_SECTORS * SECTOR})")
    print(f"header:   @ LBA {HEADER_LBA}")
    print(f"kernel:   {len(kernel)} bytes @ LBA {KERNEL_LBA}, load 0x{args.load_addr:x}, entry 0x{entry:x}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
