# Moonshine

Moonshine is a small two-stage BIOS bootloader for x86_64 kernels. It is
maintained as an independent repository: it owns the boot sector, stage 2,
the on-disk image format, the bootinfo ABI, and the image-builder tool.

Its primary consumer is [UCS](../../UCS), but nothing in this directory
depends on UCS's build system. A kernel project can point at a checkout of
this repository, build `build/stage1.bin` and `build/stage2.bin`, pass them to
`tools/mkimage.py`, and implement the protocol in
[`include/moonshine/bootinfo.h`](include/moonshine/bootinfo.h).

## Requirements

- GNU binutils (`as`, `ld`)
- Python 3 (for `tools/mkimage.py` and the build tests)
- QEMU (`qemu-system-x86_64`) to boot the resulting image

No NASM is required; both stages are written in GNU assembly with
`.intel_syntax noprefix`.

## Build and test

```sh
make            # build/build/stage1.bin and build/stage2.bin
make clean
make test       # size/signature checks and image-builder smoke test
```

The build is relocatable and does not write outside this directory. Outputs
can be redirected with `make BUILD=/some/path`.

To build a bootable disk image for a raw kernel binary:

```sh
python3 tools/mkimage.py \
    --stage1 build/stage1.bin \
    --stage2 build/stage2.bin \
    --kernel /path/to/kernel.bin \
    --output /path/to/disk.img
```

The kernel is loaded at `0x100000` and entered with the bootinfo pointer in
`RDI`. Before entering protected mode stage 2 also asks VBE for a 32-bit
linear framebuffer mode (preferring 1024x768) and records its geometry in
bootinfo, leaving the framebuffer fields zero when VBE is unavailable. See
[`docs/PROTOCOL.md`](docs/PROTOCOL.md) for the complete contract.

## Repository layout

```
stage1.S, stage1.ld      512-byte MBR loader (LBA 0)
stage2.S, stage2.ld      31-sector second stage (LBA 1..31)
include/moonshine/       canonical boot protocol header
tools/mkimage.py         raw disk image builder
tests/test_build.py      standalone build/image smoke test
docs/PROTOCOL.md         image layout, bootinfo, paging and entry contract
```

## Using Moonshine from UCS

The UCS repository keeps its Moonshine checkout in `moonshine/` and treats it
as an external dependency. Its Makefile exposes `MOONSHINE_DIR` (default:
`moonshine`) and uses the artifacts produced by this repository's Makefile:

```sh
make -C /path/to/UCS MOONSHINE_DIR=/path/to/moonshine
```

UCS adds `$(MOONSHINE_DIR)/include` to its compiler include path so the kernel
consumes the protocol header directly from this repository. This keeps the
bootloader source, build rules, tests and ABI documentation together in one
place while allowing the two projects to be versioned and released separately.
