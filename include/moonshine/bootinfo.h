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

struct moonshine_bootinfo {
    uint32_t magic;             /* +0  MOONSHINE_BOOTINFO_MAGIC */
    uint32_t version;           /* +4  MOONSHINE_BOOTINFO_VERSION */
    uint32_t boot_drive;        /* +8  BIOS drive number */
    uint32_t e820_count;        /* +12 number of valid E820 entries */
    uint64_t kernel_phys;       /* +16 physical load address */
    uint64_t kernel_size;       /* +24 size of raw kernel image in bytes */
    uint32_t screen_cols;       /* +32 BIOS text columns */
    uint32_t screen_rows;       /* +36 BIOS text rows */
    uint32_t reserved0;         /* +40 */
    uint32_t reserved1;         /* +44 */
    struct moonshine_e820_entry e820[MOONSHINE_E820_MAX]; /* +48 */
} __attribute__((packed));
