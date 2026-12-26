#pragma once

#include <stdint.h>

/*
 * Moonshine boot protocol shared between the bootloader and the kernel.
 *
 * This header is the canonical host-side description of the structures that
 * Moonshine stage 2 builds in low memory. The assembly in stage2.S uses the
 * same offsets and constants; keep the two in sync when changing the ABI.
 */

/* --- Disk image header (read by stage 2 from LBA 32) -------------------- */
#define MOONSHINE_IMAGE_MAGIC       0x4B534355u   /* "UCSK" little-endian */
#define MOONSHINE_IMAGE_VERSION     1u
#define MOONSHINE_HEADER_LBA        32u
#define MOONSHINE_KERNEL_LBA        33u
#define MOONSHINE_KERNEL_LOAD       0x00100000ULL
#define MOONSHINE_KERNEL_MAX_SIZE   (16ULL * 1024 * 1024)
#define MOONSHINE_STAGE2_LBA        1u
#define MOONSHINE_STAGE2_SECTORS    31u
#define MOONSHINE_STAGE2_MAX_SIZE   (MOONSHINE_STAGE2_SECTORS * 512ULL)

/* --- Image header flags (u32 at header offset +40) ---------------------- */
#define MOONSHINE_HDR_FLAG_PARTITIONS  0x1u  /* disk has an MBR partition table */

/* --- Bootinfo passed to the kernel in RDI ------------------------------- */
#define MOONSHINE_BOOTINFO_ADDR     0x5000ULL
#define MOONSHINE_BOOTINFO_MAGIC    0x42534355u   /* "UCSB" little-endian */
#define MOONSHINE_BOOTINFO_VERSION  1u
#define MOONSHINE_E820_MAX          128u

#define MOONSHINE_E820_USABLE       1u

struct moonshine_e820_entry {
    uint64_t base;
    uint64_t length;
    uint32_t type;
    uint32_t acpi_attr;
} __attribute__((packed));

/*
 * Tables inside bootinfo.
 *
 * Stage 2 zeroes a 4 KiB bootinfo block at 0x5000. The E820 array occupies
 * +48 .. +3120 (128 entries x 24 bytes), followed by 16 reserved bytes, the
 * partition table at +3136 .. +3200, and the framebuffer description at
 * +3200 .. +3256:
 *
 *   +3136 .. +3200   moonshine_partition[4]
 *   +3200 .. +3256   moonshine_framebuffer
 *
 * Stage 2 fills the partition table from the MBR when the image header has
 * MOONSHINE_HDR_FLAG_PARTITIONS set; otherwise all entries stay zero and
 * the kernel falls back to the flat (header-provided) kernel LBA.
 */
#define MOONSHINE_BOOTINFO_PARTITIONS_OFF  3136u  /* byte offset in bootinfo */
#define MOONSHINE_PARTITIONS_MAX           4u

#define MOONSHINE_PART_BOOT    0x01u   /* entry flags: boot partition   */
#define MOONSHINE_PART_KERNEL  0x02u   /* entry flags: kernel partition */
#define MOONSHINE_PART_SYSTEM  0x04u   /* entry flags: system data      */
#define MOONSHINE_PART_USER    0x08u   /* entry flags: user data        */
#define MOONSHINE_PART_ACTIVE  0x80u   /* entry flags: active (0x80 MBR) */

struct moonshine_partition {
    uint8_t  flags;         /* +0  MOONSHINE_PART_* flags */
    uint8_t  mbr_type;      /* +1  raw MBR partition type byte */
    uint16_t reserved;      /* +2  zero */
    uint32_t start_lba;     /* +4  absolute start LBA on disk */
    uint32_t num_sectors;   /* +8  partition length in sectors */
    uint32_t reserved2;     /* +12 zero */
} __attribute__((packed));  /* 16 bytes per entry */

/*
 * Linear framebuffer description filled by Moonshine using VBE.
 *
 * Stage 2 selects a 32-bit direct-color VBE mode with a linear framebuffer
 * (preferring 1024x768), sets it before entering protected mode, and stores
 * the resulting geometry at bootinfo + MOONSHINE_BOOTINFO_FRAMEBUFFER_OFF
 * (immediately after the partition table). If no suitable VBE mode is
 * available, "type" stays zero (MOONSHINE_FB_TYPE_NONE) and kernels should
 * fall back to a VGA text console.
 */
#define MOONSHINE_BOOTINFO_FRAMEBUFFER_OFF  3200u  /* byte offset in bootinfo */
#define MOONSHINE_FB_TYPE_NONE              0u
#define MOONSHINE_FB_TYPE_LINEAR_RGB        1u

struct moonshine_framebuffer {
    uint64_t address;           /* +0  physical address of linear framebuffer */
    uint32_t pitch;             /* +8  bytes per scanline */
    uint32_t width;             /* +12 pixels per scanline */
    uint32_t height;            /* +16 scanlines */
    uint32_t bpp;               /* +20 bits per pixel */
    uint32_t red_mask_size;     /* +24 red channel bits */
    uint32_t red_pos;           /* +28 red channel bit position */
    uint32_t green_mask_size;   /* +32 green channel bits */
    uint32_t green_pos;         /* +36 green channel bit position */
    uint32_t blue_mask_size;    /* +40 blue channel bits */
    uint32_t blue_pos;          /* +44 blue channel bit position */
    uint32_t type;              /* +48 MOONSHINE_FB_TYPE_* */
    uint32_t reserved;          /* +52 zero */
} __attribute__((packed));      /* 56 bytes */

struct moonshine_bootinfo {
    uint32_t magic;             /* +0  MOONSHINE_BOOTINFO_MAGIC */
    uint32_t version;           /* +4  MOONSHINE_BOOTINFO_VERSION */
    uint32_t boot_drive;        /* +8  BIOS drive number */
    uint32_t e820_count;        /* +12 number of valid E820 entries */
    uint64_t kernel_phys;       /* +16 physical load address */
    uint64_t kernel_size;       /* +24 size of raw kernel image in bytes */
    uint32_t screen_cols;       /* +32 BIOS text columns */
    uint32_t screen_rows;       /* +36 BIOS text rows */
    uint32_t partitions_flags;  /* +40 MOONSHINE_HDR_FLAG_PARTITIONS if parsed */
    uint32_t reserved1;         /* +44 */
    struct moonshine_e820_entry e820[MOONSHINE_E820_MAX]; /* +48 .. +3120 */
    uint8_t reserved2[16];      /* +3120 .. +3136 (keeps partitions 16-byte aligned) */
    struct moonshine_partition partitions[MOONSHINE_PARTITIONS_MAX]; /* +3136 .. +3200 */
    struct moonshine_framebuffer framebuffer; /* +3200 .. +3256 */
} __attribute__((packed));
