# Moonshine v0.1.0 Release Notes

## What's New

- **Moonshine is now a standalone repository** — the bootloader has been
  extracted from `boot/` into its own `moonshine/` directory with its own
  Makefile, README, protocol header/docs, image builder, `.gitignore`, and
  build test.

- **Canonical boot protocol** moved to `moonshine/include/moonshine/bootinfo.h`.
  UCS now consumes `<moonshine/bootinfo.h>` and uses
  `struct moonshine_bootinfo`, `struct moonshine_e820_entry`,
  `MOONSHINE_BOOTINFO_*` and `MOONSHINE_E820_*` constants.

- **Top-level UCS Makefile** treats Moonshine as an external dependency via
  `MOONSHINE_DIR ?= moonshine`. Builds through `$(MAKE) -C $(MOONSHINE_DIR) all`.
  `make MOONSHINE_DIR=../moonshine` works for external checkouts.

- **Moonshine image builder** `moonshine/tools/mkimage.py` validates kernel
  size ≤16 MiB, requires load address `0x100000`, and supports optional
  `--entry`.

- **Bootable image size**: disk image ≥4 MiB; kernel ≤16 MiB. The 512-byte
  stage 1 loads stage 2 via BIOS extended disk reads and jumps to it at
  `BOOT_STACK_TOP`.

- **Protocol contract** lives in `docs/PROTOCOL.md`; fixed `moonshine_bootinfo`
  structure at `0x5000` carries the E820 map, boot drive, kernel location and
  size. MOONSHINE_BOOTINFO_MAGIC=0xBADBAD00, MOONSHINE_BOOTINFO_VERSION=1.

- **Moonshine repo initialised** on branch `main`; initial commit
  `0ae576a Initial standalone Moonshine bootloader`; working tree clean; no
  remote configured. Remote added to `https://github.com/OpenSoft-Foundation/moonshine.git`.

- **`make -C moonshine test`** passes: stage1 (512 B) + stage2 (1,372 B) +
  image builder.

- **UCS `make clean && make && make test`** succeeds with 0 warnings:
  - `[PASS] serial shell / memory / ring-3 test`
  - `[PASS] PS/2 keyboard IRQ test`

- **README.md** and **docs/ARCHITECTURE.md** updated to describe
  `moonshine/` as a separate repo and reference `moonshine/docs/PROTOCOL.md`.

## Removed / Renamed

- Legacy `boot/` directory removed from UCS tree (contents moved to
  `moonshine/`).
- Old kernel header `kernel/include/ucs/bootinfo.h` removed; all code now
  uses `moonshine/bootinfo.h` names.
- Old naming (`ucs_bootinfo`, `ucs_e820_entry`, `UCS_*`) replaced with
  Moonshine protocol names (`struct moonshine_bootinfo`, etc.).

## Build System

```sh
# From the UCS workspace:
make              # builds Moonshine + kernel + disk image
make clean        # cleans both UCS and Moonshine build dirs
make run          # boots QEMU serial-only
make test         # runs all smoke tests
```

To point at a separate Moonshine checkout:
```sh
make MOONSHINE_DIR=/path/to/moonshine all
```

## Protocol Highlights

- **Fixed structure at 0x5000**: `struct moonshine_bootinfo` with
  `magic`, `version`, `kernel_phys`, `kernel_size`, `boot_drive`, `e820_count`,
  `e820[]`. See `include/moonshine/bootinfo.h` for exact layout.

- **Stage 1** (512 B): MBR entry, loads stage 2 via LBA reads, jumps to it.

- **Stage 2** (1372 B): Collects E820, initializes screen, reads kernel from
  disk via ATA PIO, builds 2 MiB identity page tables, switches to PAE 32-bit,
  then 64-bit long mode, enters kernel at `0x100000`.

- **Image builder** `tools/mkimage.py`: packs stage1 + stage2 + kernel into a
  raw disk image (≥4 MiB, kernel ≤16 MiB). Validates size and load address.
```

