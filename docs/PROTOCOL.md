# Moonshine boot protocol

This document is the canonical description of the contract between Moonshine
and the kernel it boots. Host-side constants and structures live in
[`include/moonshine/bootinfo.h`](../include/moonshine/bootinfo.h).

## Disk layout

`tools/mkimage.py` builds a raw image with this layout:

| LBA | Contents |
| --- | --- |
| 0 | Stage 1 MBR (512 bytes, ends in `0x55 0xAA`) |
| 1..31 | Stage 2, zero-padded to 31 sectors (maximum 15,872 bytes) |
| 32 | Image header (512 bytes) |
| 33... | Raw kernel binary, zero-padded to a sector boundary |

The image is at least 4 MiB by default. The kernel may be at most 16 MiB and
must be loaded at physical `0x100000`.

### Image header (LBA 32)

| Offset | Size | Field |
| --- | --- | --- |
| +0 | 4 | magic `"UCSK"` (`0x4B534355` little-endian) |
| +4 | 4 | version = 1 |
| +8 | 8 | kernel size in bytes (`u64`, high half must be zero) |
| +16 | 8 | kernel load address, must be `0x100000` |
| +24 | 8 | entry point (for the raw kernel format this equals the load address) |
| +32 | 8 | kernel start LBA (33 for images produced by `mkimage.py`) |
| +40..511 | | zero padding |

Stage 2 validates the magic, version, size (non-zero and at most 16 MiB),
load address, and the 64-bit fields' upper halves. It loads the kernel as a
raw binary to `0x100000`; execution always begins at `0x100000`.

## Stage 1

Loaded by the BIOS at `0x7c00`. It:

1. Sets up real-mode segments and a stack at `0x7c00`.
2. Verifies BIOS `INT 13h` LBA extensions.
3. Reads 31 sectors from LBA 1 to `0000:8000` using an 8-byte-aligned DAP.
4. Far-jumps to `0000:8000` with the BIOS boot drive still in `DL`.

Its diagnostics go through the BIOS teletype interrupt.

## Stage 2

Stage 2 is linked at `0x8000` and runs first in 16-bit real mode:

1. Initializes COM1 and prints `Moonshine stage 2`.
2. Enables A20, collects the E820 map (up to 128 entries) into bootinfo,
   and initializes the screen geometry fields to 80 columns x 25 rows.
3. Queries VBE (`INT 10h` functions `4F00h`/`4F01h`/`4F02h`) and, when
   available, selects a 32-bit direct-color linear-framebuffer mode,
   preferring 1024x768, then 800x600, then 640x480, then any other valid
   mode at least 640x480 that fits in video memory and below 4 GiB. The
   chosen geometry is written to the bootinfo framebuffer structure. If no
   suitable mode exists, the framebuffer type stays zero and the kernel can
   fall back to VGA text.
4. Switches to 32-bit protected mode.
5. Reads the image header from LBA 32, validates it, and loads the kernel
   with ATA PIO to `0x100000`, in chunks of at most 128 sectors.
6. Builds 2 MiB identity mappings for the first 4 GiB:
   - PML4 at `0x10000`, entry 0 -> PDPT at `0x11000`
   - PDPT entries 0..3 -> page directories at `0x12000..0x15000`
   - 2048 PDEs, each `present | writable | PS`, covering `0..0xFFFFFFFF`
7. Enables PAE, loads CR3, sets `EFER.LME | EFER.NXE`, enables paging, loads
   a flat 64-bit GDT, and enters long mode.
8. Loads 64-bit data segments, sets `RSP = 0x90000`, places the bootinfo
   address in `RDI`, and jumps to `0x100000`.

If any check fails, stage 2 reports an error to the serial console and halts.

## Bootinfo

Moonshine writes a 4 KiB bootinfo block at physical/virtual `0x5000` before
entering the kernel. The kernel receives its address in `RDI`.

| Offset | Size | Field |
| --- | --- | --- |
| +0 | 4 | magic `0x42534355` (`"UCSB"` little-endian) |
| +4 | 4 | version = 1 |
| +8 | 4 | BIOS boot drive number |
| +12 | 4 | number of valid E820 entries |
| +16 | 8 | kernel physical load address (`0x100000`) |
| +24 | 8 | kernel image size in bytes |
| +32 | 4 | text columns (stage 2 currently writes 80) |
| +36 | 4 | text rows (stage 2 currently writes 25) |
| +40 | 4 | partition flags (`MOONSHINE_HDR_FLAG_PARTITIONS` when the MBR was parsed) |
| +44 | 4 | reserved, zero |
| +48 | 128 x 24 | E820 entries |
| +3120 | 16 | reserved (padding to the 16-byte-aligned partition table) |
| +3136 | 4 x 16 | partition entries |
| +3200 | 56 | framebuffer description |

Each E820 entry is packed as:

| Offset | Size | Field |
| --- | --- | --- |
| +0 | 8 | base address |
| +8 | 8 | length in bytes |
| +16 | 4 | type (`1` = usable RAM) |
| +20 | 4 | ACPI 3.0 attributes (default `1` if BIOS returns 20 bytes) |

The bootinfo block is zeroed first, so unused E820 slots are zero.

### Partition entries

When the image header has the partition flag set, stage 2 parses the MBR
partition table and mirrors each non-empty slot into the four bootinfo
entries:

| Offset | Size | Field |
| --- | --- | --- |
| +0 | 1 | role/status flags: `0x01` boot, `0x02` kernel, `0x04` system, `0x08` user, `0x80` active |
| +1 | 1 | raw MBR partition type byte |
| +2 | 2 | reserved, zero |
| +4 | 4 | absolute start LBA on disk |
| +8 | 4 | partition length in sectors |
| +12 | 4 | reserved, zero |

Empty slots remain zero; kernels fall back to the kernel LBA from the image
header when no partition table was mirrored.

### Framebuffer description

Stage 2 fills this structure after programming a VBE linear-framebuffer mode.
If no suitable mode is available the whole structure stays zero (in
particular `type == MOONSHINE_FB_TYPE_NONE`).

| Offset | Size | Field |
| --- | --- | --- |
| +0 | 8 | physical address of the linear framebuffer (high half zero) |
| +8 | 4 | bytes per scanline (pitch) |
| +12 | 4 | horizontal resolution in pixels |
| +16 | 4 | vertical resolution in scanlines |
| +20 | 4 | bits per pixel (stage 2 selects 32) |
| +24 | 4 | red channel mask size in bits |
| +28 | 4 | red channel bit position |
| +32 | 4 | green channel mask size in bits |
| +36 | 4 | green channel bit position |
| +40 | 4 | blue channel mask size in bits |
| +44 | 4 | blue channel bit position |
| +48 | 4 | framebuffer type: `0` none, `1` linear RGB (`MOONSHINE_FB_TYPE_LINEAR_RGB`) |
| +52 | 4 | reserved, zero |

The framebuffer lies below 4 GiB, so it is covered by the identity mappings
installed by stage 2. Kernels should still validate the geometry and mask
fields before using the memory.

## Kernel entry state

At entry to the kernel:

- Long mode is active (EFER.LME=1, EFER.NXE=1), PAE paging enabled.
- The first 4 GiB are identity-mapped with supervisor 2 MiB pages.
- `CS` is a flat 64-bit ring-0 code segment and `DS/ES/FS/GS/SS` are flat
  ring-0 data segments (GDT selectors `0x18` and `0x20` in stage 2's GDT).
- Interrupts are disabled (`CLI` was executed before the mode switch).
- `RSP = 0x90000` (a temporary boot stack).
- `RDI = 0x5000` (bootinfo).
- The kernel is loaded at physical `0x100000` and entered there.

The kernel is responsible for replacing the GDT/IDT, installing its own page
tables, reserving bootinfo and low memory, and clearing its BSS.
