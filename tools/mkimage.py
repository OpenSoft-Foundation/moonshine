#!/usr/bin/env python3
"""Build a bootable raw disk image for Moonshine.

Flat layout (default):
    LBA 0        Moonshine stage 1 (512-byte MBR, ends in 0x55AA)
    LBA 1..31    Moonshine stage 2 (padded to 31 sectors)
    LBA 32       image header (512 bytes, magic "UCSK")
    LBA 33...    raw kernel binary, padded to a sector boundary

Partitioned layout (--partition), for HDD-style installs with
boot/kernel/system/user separation:
    LBA 0        stage 1 with a classic MBR partition table at bytes 446..509
                   P1: kernel partition (active), starts at LBA 33
                   P2: system data partition
                   P3: user data partition
    LBA 1..31    stage 2 (unchanged - still raw sectors, outside any partition)
    LBA 32       image header, with partition flags and role indices
    LBA 33...    kernel binary (start of the kernel partition)

The kernel still loads from the absolute LBA recorded in the header, so the
boot path is identical in both modes. With --partition, stage 2 additionally
parses the MBR and passes the partition table to the kernel through bootinfo
(header flags +40, role indices +44/+48/+52, mirrored entries at +3136).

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

# Header flags (u32 at header +40)
HDR_FLAG_PARTITIONS = 0x1

# MBR geometry
MBR_PART_TABLE_OFF = 446      # partition table offset inside the MBR sector
MBR_SIGNATURE = b"\x55\xaa"   # at MBR bytes 510..511
MBR_MAX_PARTITIONS = 4

# MBR partition type bytes we write
MBR_TYPE_UCS = 0x83           # Linux-native style data partition

# Bootinfo role bits (mirrored in include/moonshine/bootinfo.h)
PART_KERNEL = 0x02
PART_SYSTEM = 0x04
PART_USER = 0x08


def align_up(value: int, alignment: int) -> int:
    return (value + alignment - 1) // alignment * alignment


def mbr_partition_entry(active: bool, part_type: int, start_lba: int,
                        num_sectors: int) -> bytes:
    """Pack one 16-byte classic MBR partition entry."""
    if not (0 <= start_lba <= 0xFFFFFFFF and 0 <= num_sectors <= 0xFFFFFFFF):
        raise ValueError("partition geometry exceeds 32-bit LBA range")
    return struct.pack(
        "<B3sB3sII",
        0x80 if active else 0x00,   # bootable flag
        b"\x00" * 3,                # start CHS (unused, LBA addressing)
        part_type,
        b"\x00" * 3,                # end CHS (unused)
        start_lba,
        num_sectors,
    )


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
    parser.add_argument("--partition", action="store_true",
                        help="write an MBR partition table (kernel/system/user)")
    parser.add_argument("--kernel-part", type=int, default=1, choices=range(1, 5),
                        help="MBR slot for the kernel partition (default: 1)")
    parser.add_argument("--sys-part", type=int, default=2, choices=range(1, 5),
                        help="MBR slot for the system data partition (default: 2)")
    parser.add_argument("--user-part", type=int, default=3, choices=range(1, 5),
                        help="MBR slot for the user data partition (default: 3)")
    parser.add_argument("--sys-size", type=lambda s: int(s, 0), default=16 * 1024 * 1024,
                        help="system data partition size in bytes (default: 16 MiB)")
    parser.add_argument("--user-size", type=lambda s: int(s, 0), default=16 * 1024 * 1024,
                        help="user data partition size in bytes (default: 16 MiB)")
    args = parser.parse_args()

    stage1 = Path(args.stage1).read_bytes()
    stage2 = Path(args.stage2).read_bytes()
    kernel = Path(args.kernel).read_bytes()

    if len(stage1) != SECTOR:
        sys.exit(f"stage1 must be exactly {SECTOR} bytes (got {len(stage1)})")
    if stage1[-2:] != MBR_SIGNATURE:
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

    roles = {
        args.kernel_part - 1: "kernel",
        args.sys_part - 1: "system",
        args.user_part - 1: "user",
    }
    if args.partition and len(roles) != 3:
        sys.exit("kernel, system and user partitions must use distinct MBR slots")

    # --- Partition layout -------------------------------------------------
    kernel_sectors = align_up(len(kernel), SECTOR) // SECTOR
    part_start = {i: 0 for i in range(MBR_MAX_PARTITIONS)}
    part_sectors = {i: 0 for i in range(MBR_MAX_PARTITIONS)}
    image_end = HEADER_LBA + 1 + kernel_sectors

    if args.partition:
        # Kernel partition begins at the kernel's LBA; stage 2 occupies
        # LBA 1..31 and the header sits at LBA 32, all before it.
        part_start[args.kernel_part - 1] = KERNEL_LBA
        part_sectors[args.kernel_part - 1] = kernel_sectors

        cursor = KERNEL_LBA + kernel_sectors
        for slot, size_bytes in ((args.sys_part - 1, args.sys_size),
                                 (args.user_part - 1, args.user_size)):
            part_start[slot] = cursor
            part_sectors[slot] = align_up(size_bytes, SECTOR) // SECTOR
            cursor += part_sectors[slot]
        image_end = cursor

    # --- Image header ------------------------------------------------------
    #   +0  magic "UCSK"        +4  version (u32)
    #   +8  kernel size (u64)   +16 load address (u64)
    #   +24 entry point (u64)   +32 kernel start LBA (u64)
    #   +40 flags (u32)         +44 kernel part index (u32)
    #   +48 system part index (u32)  +52 user part index (u32)
    header_flags = HDR_FLAG_PARTITIONS if args.partition else 0
    none_index = 0xFFFFFFFF
    header = struct.pack(
        "<4sIQQQQIIII",
        IMAGE_MAGIC,
        IMAGE_VERSION,
        len(kernel),
        args.load_addr,
        entry,
        KERNEL_LBA,
        header_flags,
        (args.kernel_part - 1) if args.partition else none_index,
        (args.sys_part - 1) if args.partition else none_index,
        (args.user_part - 1) if args.partition else none_index,
    )
    header = header.ljust(SECTOR, b"\x00")

    # --- Stage 1 / MBR -----------------------------------------------------
    mbr = bytearray(stage1)
    if args.partition:
        table_area = bytes(mbr[MBR_PART_TABLE_OFF:MBR_PART_TABLE_OFF + 64])
        if table_area.strip(b"\x00"):
            sys.exit("stage1 code overlaps the MBR partition table area (bytes 446..509)")
        for slot in range(MBR_MAX_PARTITIONS):
            if part_start[slot] == 0:
                entry_bytes = b"\x00" * 16          # empty slot
            else:
                entry_bytes = mbr_partition_entry(
                    active=(slot == args.kernel_part - 1),
                    part_type=MBR_TYPE_UCS,
                    start_lba=part_start[slot],
                    num_sectors=part_sectors[slot],
                )
            mbr[MBR_PART_TABLE_OFF + 16 * slot:
                MBR_PART_TABLE_OFF + 16 * slot + 16] = entry_bytes

    # --- Assemble the image --------------------------------------------------
    image = bytearray()
    image += mbr
    image += stage2.ljust(STAGE2_SECTORS * SECTOR, b"\x00")
    image += header
    image += kernel
    image += b"\x00" * (align_up(len(image), SECTOR) - len(image))

    # Grow the image to cover the declared partitions (and --min-size).
    target_size = max(args.min_size, image_end * SECTOR)
    if len(image) < target_size:
        image += b"\x00" * (target_size - len(image))

    out = Path(args.output)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_bytes(image)

    print(f"image:    {out} ({len(image)} bytes)")
    print(f"stage1:   512 bytes @ LBA 0")
    print(f"stage2:   {len(stage2)} bytes @ LBA {STAGE2_LBA} (max {STAGE2_SECTORS * SECTOR})")
    print(f"header:   @ LBA {HEADER_LBA} (flags 0x{header_flags:x})")
    print(f"kernel:   {len(kernel)} bytes @ LBA {KERNEL_LBA}, load 0x{args.load_addr:x}, entry 0x{entry:x}")
    if args.partition:
        names = {args.kernel_part - 1: "kernel", args.sys_part - 1: "system",
                 args.user_part - 1: "user"}
        print(f"partitions: MBR table @ byte {MBR_PART_TABLE_OFF}")
        for slot in range(MBR_MAX_PARTITIONS):
            if part_start[slot]:
                print(f"  slot {slot + 1} ({names[slot]:>7}): "
                      f"start LBA {part_start[slot]}, "
                      f"{part_sectors[slot]} sectors "
                      f"({part_sectors[slot] * SECTOR // 1024} KiB)")
            else:
                print(f"  slot {slot + 1} (  empty)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
