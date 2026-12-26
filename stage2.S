/* Moonshine stage 2
 *
 * Runs at 0x8000. Performs:
 *   1. serial init + diagnostics, A20 enable
 *   2. E820 memory map collection (into bootinfo at 0x5000)
 *   3. switch to 32-bit protected mode (flat model)
 *   4. load an ATA PIO kernel image from the boot disk
 *   5. build identity page tables for 0..4 GiB using 2 MiB pages
 *   6. enable PAE + long mode and enter the 64-bit kernel at its load address
 *
 * Disk layout expected (built by tools/mkimage.py in this repository):
 *   LBA 0        stage 1 (this loader's first stage)
 *   LBA 1..31    stage 2 (this file, max 15872 bytes)
 *   LBA 32       image header ("UCSK", version, size, load address, entry, lba)
 *   LBA 33...    kernel raw binary
 *
 * Bootinfo layout (see include/moonshine/bootinfo.h):
 *   +0    magic "UCSB" (0x42534355)
 *   +4    version
 *   +8    boot drive
 *   +12   e820 count
 *   +16   kernel physical address
 *   +24   kernel size in bytes
 *   +32   screen columns
 *   +36   screen rows
 *   +40   partition flags (header flags if MBR parsed)
 *   +44   reserved
 *  48    e820 array (128 x 24 bytes)
 *   +3136 partition table (4 x 16 bytes)
 *   +3200 framebuffer description (56 bytes, filled by VBE setup)
 */

.equ BOOTINFO,       0x5000
.equ E820_BUF,       0x5030
.equ E820_MAX,       128
.equ FB_OFF,         3200        /* bootinfo + framebuffer struct */
.equ VBE_INFO_BUF,   0x6000      /* 512-byte VBE controller info */
.equ VBE_MODE_BUF,   0x6200      /* 256-byte VBE mode info */
.equ HEADER_LBA,     32
.equ HEADER_BUF,     0x70000
.equ MBR_BUF,        0x70200        /* MBR scratch, just past the header */
.equ PML4_ADDR,      0x10000
.equ PDPT_ADDR,      0x11000
.equ PD_ADDR,        0x12000
.equ KERNEL_LOAD,    0x100000
.equ BOOT_STACK_TOP, 0x90000
.equ MAX_KERNEL_SIZE, 16*1024*1024

.code16
.intel_syntax noprefix
.section .text
.global _start16

_start16:
    cli
    cld
    xor ax, ax
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov sp, 0x7c00
    sti

    mov byte ptr [boot_drive], dl

    call serial_init16
    mov si, offset msg_stage2
    call serial_puts16

    /* Enable A20 via BIOS, then fast A20 as a fallback. */
    mov ax, 0x2401
    int 0x15
    in al, 0x92
    or al, 2
    and al, 0xfe
    out 0x92, al

    /* Zero bootinfo (4 KiB). */
    xor ax, ax
    mov es, ax
    mov di, BOOTINFO
    mov cx, 0x800
    rep stosw

    mov dword ptr [BOOTINFO + 0], 0x42534355   /* "UCSB" */
    mov dword ptr [BOOTINFO + 4], 1            /* version */
    xor eax, eax
    mov al, byte ptr [boot_drive]
    mov dword ptr [BOOTINFO + 8], eax
    mov dword ptr [BOOTINFO + 32], 80
    mov dword ptr [BOOTINFO + 36], 25

    /* Collect the E820 memory map. */
    mov di, E820_BUF
    xor ebx, ebx
    xor bp, bp
.L_e820_loop:
    mov eax, 0xe820
    mov edx, 0x534d4150                 /* "SMAP" */
    mov ecx, 24
    mov dword ptr [di + 20], 1          /* default ACPI 3.0 attr */
    int 0x15
    jc .L_e820_done
    cmp eax, 0x534d4150
    jne .L_e820_done
    /* BIOS may return 20 bytes; attr already defaulted to 1. */
    inc bp
    add di, 24
    cmp bp, E820_MAX
    jae .L_e820_done
    test ebx, ebx
    jnz .L_e820_loop
.L_e820_done:
    xor eax, eax
    mov ax, bp
    mov dword ptr [BOOTINFO + 12], eax

    mov si, offset msg_e820
    call serial_puts16

    /* Set up a linear VBE framebuffer if the firmware supports one. */
    call vbe_init16

    /* Enter 32-bit protected mode. */
    cli
    lgdt [gdt_ptr]
    mov eax, cr0
    or eax, 1
    mov cr0, eax
    .byte 0x66, 0xea
    .long pm32
    .word 0x08

/* ------------------------------------------------------------------------- */
/* 16-bit helpers                                                            */
/* ------------------------------------------------------------------------- */

serial_init16:
    mov dx, 0x3f9
    xor al, al
    out dx, al
    mov dx, 0x3fb
    mov al, 0x80
    out dx, al
    mov dx, 0x3f8
    mov al, 0x01
    out dx, al
    mov dx, 0x3f9
    xor al, al
    out dx, al
    mov dx, 0x3fb
    mov al, 0x03
    out dx, al
    mov dx, 0x3fa
    mov al, 0xc7
    out dx, al
    mov dx, 0x3fc
    mov al, 0x0b
    out dx, al
    ret

serial_putc16:
    push ax
    push dx
    mov ah, al
    mov dx, 0x3fd
.L_sp16_wait:
    in al, dx
    test al, 0x20
    jz .L_sp16_wait
    mov dx, 0x3f8
    mov al, ah
    out dx, al
    pop dx
    pop ax
    ret

serial_puts16:
    push ax
    push si
.L_sps16_loop:
    mov al, byte ptr [si]
    test al, al
    jz .L_sps16_done
    call serial_putc16
    inc si
    jmp .L_sps16_loop
.L_sps16_done:
    pop si
    pop ax
    ret

/* ------------------------------------------------------------------------- */
/* VBE framebuffer setup (real mode, before entering protected mode)         */
/*                                                                           */
/* Requests a 32bpp direct-color linear framebuffer mode, preferring           */
/* 1024x768, then 800x600, then 640x480, then any valid 32bpp LFB mode.       */
/* On success fills bootinfo + FB_OFF (MOONSHINE_FB_TYPE_LINEAR_RGB); on      */
/* failure leaves it zeroed so the kernel falls back to VGA text.             */
/* ------------------------------------------------------------------------- */

vbe_init16:
    pusha
    push es
    push ds
    xor ax, ax
    mov es, ax
    mov ds, ax

    /* Get VBE controller information (request VBE 2.0+ fields). */
    mov dword ptr [VBE_INFO_BUF], 0x32454256   /* "VBE2" */
    mov di, VBE_INFO_BUF
    mov ax, 0x4f00
    xor cx, cx
    int 0x10
    push ax
    xor ax, ax
    mov ds, ax
    pop ax
    cmp ax, 0x004f
    jne .Lvbe_done
    cmp dword ptr [VBE_INFO_BUF], 0x41534556   /* "VESA" */
    jne .Lvbe_done

    mov ax, word ptr [VBE_INFO_BUF + 0x0e]     /* video mode list offset */
    mov word ptr [mode_list_off], ax
    mov ax, word ptr [VBE_INFO_BUF + 0x10]     /* video mode list segment */
    mov word ptr [mode_list_seg], ax
    mov ax, word ptr [VBE_INFO_BUF + 0x12]     /* total memory in 64 KiB blocks */
    mov word ptr [vbe_mem_blocks], ax
    mov ax, word ptr [mode_list_off]
    mov word ptr [scan_off], ax

    mov word ptr [best_mode], 0
    mov byte ptr [best_rank], 0xff

.Lvbe_scan_loop:
    mov ax, word ptr [mode_list_seg]
    mov es, ax
    mov si, word ptr [scan_off]
    mov cx, word ptr es:[si]
    add word ptr [scan_off], 2
    xor ax, ax
    mov es, ax
    cmp cx, 0xffff
    je .Lvbe_scan_done
    test cx, cx
    jz .Lvbe_scan_done
    mov word ptr [cur_mode], cx

    mov di, VBE_MODE_BUF
    mov ax, 0x4f01
    int 0x10
    push ax
    xor ax, ax
    mov ds, ax
    pop ax
    cmp ax, 0x004f
    jne .Lvbe_scan_next

    /* Supported + linear framebuffer attributes. */
    mov ax, word ptr [VBE_MODE_BUF + 0]
    and ax, 0x0081
    cmp ax, 0x0081
    jne .Lvbe_scan_next
    cmp byte ptr [VBE_MODE_BUF + 27], 6        /* direct color model */
    jne .Lvbe_scan_next
    cmp byte ptr [VBE_MODE_BUF + 25], 32       /* 32bpp */
    jne .Lvbe_scan_next
    cmp word ptr [VBE_MODE_BUF + 16], 0        /* pitch */
    je .Lvbe_scan_next
    cmp dword ptr [VBE_MODE_BUF + 40], 0       /* framebuffer address */
    je .Lvbe_scan_next
    cmp word ptr [VBE_MODE_BUF + 18], 640      /* width */
    jb .Lvbe_scan_next
    cmp word ptr [VBE_MODE_BUF + 20], 480      /* height */
    jb .Lvbe_scan_next

    /* Pitch must be wide enough for 32 bits per pixel. */
    movzx eax, word ptr [VBE_MODE_BUF + 18]
    shl eax, 2
    movzx ebx, word ptr [VBE_MODE_BUF + 16]
    cmp ebx, eax
    jb .Lvbe_scan_next

    /* Ensure the framebuffer fits in video memory and below 4 GiB, where
     * stage 2's identity map and the 32-bit VBE base address live. */
    movzx eax, word ptr [VBE_MODE_BUF + 16]
    movzx ecx, word ptr [VBE_MODE_BUF + 20]
    imul eax, ecx
    movzx ebx, word ptr [vbe_mem_blocks]
    shl ebx, 16
    test ebx, ebx
    jz .Lvbe_mem_ok
    cmp eax, ebx
    ja .Lvbe_scan_next
.Lvbe_mem_ok:
    mov ecx, eax
    mov eax, dword ptr [VBE_MODE_BUF + 40]
    add eax, ecx
    jc .Lvbe_scan_next

    /* Rank preferred resolutions: 1024x768 > 800x600 > 640x480 > other. */
    xor al, al
    cmp word ptr [VBE_MODE_BUF + 18], 1024
    jne .Lvbe_rank_800
    cmp word ptr [VBE_MODE_BUF + 20], 768
    jne .Lvbe_rank_800
    mov al, 3
    jmp .Lvbe_rank_done
.Lvbe_rank_800:
    cmp word ptr [VBE_MODE_BUF + 18], 800
    jne .Lvbe_rank_640
    cmp word ptr [VBE_MODE_BUF + 20], 600
    jne .Lvbe_rank_640
    mov al, 2
    jmp .Lvbe_rank_done
.Lvbe_rank_640:
    cmp word ptr [VBE_MODE_BUF + 18], 640
    jne .Lvbe_rank_done
    cmp word ptr [VBE_MODE_BUF + 20], 480
    jne .Lvbe_rank_done
    mov al, 1
.Lvbe_rank_done:
    cmp word ptr [best_mode], 0
    je .Lvbe_take_mode
    cmp al, byte ptr [best_rank]
    jbe .Lvbe_scan_next
.Lvbe_take_mode:
    mov cx, word ptr [cur_mode]
    mov word ptr [best_mode], cx
    mov byte ptr [best_rank], al
    cmp al, 3
    je .Lvbe_scan_done

.Lvbe_scan_next:
    jmp .Lvbe_scan_loop

.Lvbe_scan_done:
    mov cx, word ptr [best_mode]
    test cx, cx
    jz .Lvbe_done

    /* Re-query the chosen mode info and program the mode with LFB enabled. */
    mov di, VBE_MODE_BUF
    mov ax, 0x4f01
    int 0x10
    push ax
    xor ax, ax
    mov ds, ax
    pop ax
    cmp ax, 0x004f
    jne .Lvbe_done

    mov bx, word ptr [best_mode]
    or bx, 0x4000                              /* linear framebuffer bit */
    mov ax, 0x4f02
    int 0x10
    push ax
    xor ax, ax
    mov ds, ax
    pop ax
    cmp al, 0x4f
    jne .Lvbe_done

    /* Populate bootinfo.framebuffer (MOONSHINE_BOOTINFO_FRAMEBUFFER_OFF). */
    mov eax, dword ptr [VBE_MODE_BUF + 40]
    mov dword ptr [BOOTINFO + FB_OFF + 0], eax
    mov dword ptr [BOOTINFO + FB_OFF + 4], 0
    xor eax, eax
    mov ax, word ptr [VBE_MODE_BUF + 16]
    mov dword ptr [BOOTINFO + FB_OFF + 8], eax       /* pitch */
    xor eax, eax
    mov ax, word ptr [VBE_MODE_BUF + 18]
    mov dword ptr [BOOTINFO + FB_OFF + 12], eax      /* width */
    xor eax, eax
    mov ax, word ptr [VBE_MODE_BUF + 20]
    mov dword ptr [BOOTINFO + FB_OFF + 16], eax      /* height */
    xor eax, eax
    mov al, byte ptr [VBE_MODE_BUF + 25]
    mov dword ptr [BOOTINFO + FB_OFF + 20], eax      /* bpp */
    xor eax, eax
    mov al, byte ptr [VBE_MODE_BUF + 31]
    mov dword ptr [BOOTINFO + FB_OFF + 24], eax      /* red_mask_size */
    xor eax, eax
    mov al, byte ptr [VBE_MODE_BUF + 32]
    mov dword ptr [BOOTINFO + FB_OFF + 28], eax      /* red_pos */
    xor eax, eax
    mov al, byte ptr [VBE_MODE_BUF + 33]
    mov dword ptr [BOOTINFO + FB_OFF + 32], eax      /* green_mask_size */
    xor eax, eax
    mov al, byte ptr [VBE_MODE_BUF + 34]
    mov dword ptr [BOOTINFO + FB_OFF + 36], eax      /* green_pos */
    xor eax, eax
    mov al, byte ptr [VBE_MODE_BUF + 35]
    mov dword ptr [BOOTINFO + FB_OFF + 40], eax      /* blue_mask_size */
    xor eax, eax
    mov al, byte ptr [VBE_MODE_BUF + 36]
    mov dword ptr [BOOTINFO + FB_OFF + 44], eax      /* blue_pos */
    mov dword ptr [BOOTINFO + FB_OFF + 48], 1        /* MOONSHINE_FB_TYPE_LINEAR_RGB */

    /* Derive screen text columns/rows from the framebuffer geometry
     * (8x16 font), so the bootinfo screen fields track the active screen. */
    xor eax, eax
    mov ax, word ptr [VBE_MODE_BUF + 18]   /* width  in pixels */
    mov ebx, 8
    xor edx, edx
    div ebx
    mov dword ptr [BOOTINFO + 32], eax     /* screen_cols = width / 8 */
    xor eax, eax
    mov ax, word ptr [VBE_MODE_BUF + 20]   /* height in pixels */
    mov ebx, 16
    xor edx, edx
    div ebx
    mov dword ptr [BOOTINFO + 36], eax     /* screen_rows = height / 16 */

.Lvbe_done:
    pop ds
    pop es
    popa
    ret

/* ------------------------------------------------------------------------- */
/* 32-bit protected mode                                                     */
/* ------------------------------------------------------------------------- */

.code32
pm32:
    mov ax, 0x10
    mov ds, ax
    mov es, ax
    mov fs, ax
    mov gs, ax
    mov ss, ax
    mov esp, BOOT_STACK_TOP
    cld

    call serial_init32
    mov esi, offset msg_pm32
    call serial_puts32

    /* Read the image header at LBA 32. */
    mov ebx, HEADER_LBA
    mov edi, HEADER_BUF
    mov ecx, 1
    call ata_read

    cmp dword ptr [HEADER_BUF + 0], 0x4b534355   /* "UCSK" */
    jne .Lerr_header
    cmp dword ptr [HEADER_BUF + 4], 1
    jne .Lerr_header

    mov eax, dword ptr [HEADER_BUF + 8]          /* kernel size low */
    mov edx, dword ptr [HEADER_BUF + 12]         /* kernel size high */
    test edx, edx
    jnz .Lerr_header
    test eax, eax
    jz .Lerr_header
    cmp eax, MAX_KERNEL_SIZE
    ja .Lerr_header
    mov dword ptr [kernel_size], eax

    cmp dword ptr [HEADER_BUF + 16], KERNEL_LOAD
    jne .Lerr_header
    cmp dword ptr [HEADER_BUF + 20], 0
    jne .Lerr_header

    mov dword ptr [BOOTINFO + 16], KERNEL_LOAD
    mov dword ptr [BOOTINFO + 20], 0
    mov dword ptr [BOOTINFO + 24], eax
    mov dword ptr [BOOTINFO + 28], 0

    mov eax, dword ptr [HEADER_BUF + 32]         /* kernel LBA */
    mov edx, dword ptr [HEADER_BUF + 36]
    test edx, edx
    jnz .Lerr_header
    mov dword ptr [cur_lba], eax

    mov dword ptr [cur_dest], KERNEL_LOAD
    mov eax, dword ptr [kernel_size]
    add eax, 511
    shr eax, 9
    mov dword ptr [sectors_left], eax

.L_chunk_loop:
    mov eax, dword ptr [sectors_left]
    test eax, eax
    jz .L_loaded
    cmp eax, 128
    jbe .L_chunk_ok
    mov eax, 128
.L_chunk_ok:
    mov dword ptr [chunk_count], eax
    mov ecx, eax
    mov ebx, dword ptr [cur_lba]
    mov edi, dword ptr [cur_dest]
    call ata_read

    mov ecx, dword ptr [chunk_count]
    add dword ptr [cur_lba], ecx
    mov eax, ecx
    shl eax, 9
    add dword ptr [cur_dest], eax
    sub dword ptr [sectors_left], ecx
    jmp .L_chunk_loop

.L_loaded:
    mov esi, offset msg_loaded
    call serial_puts32

    /* --- Parse the MBR partition table, if the image has one ------------- */
    /* Image header fields (see bootinfo.h):
     *   +40 flags       bit 0 = MBR partition table present
     *   +44 kernel partition index (0..3, or 0xFFFFFFFF = none)
     *   +48 system data partition index
     *   +52 user data partition index
     * On success the four entries are mirrored into bootinfo at +3136
     * (16 bytes each) and bootinfo+40 receives the flags value. Empty
     * MBR slots stay zero because stage 2 zeroed the bootinfo block.
     */
    mov eax, dword ptr [HEADER_BUF + 40]         /* header flags */
    test eax, 1
    jz .L_no_partitions                          /* legacy flat image */
    mov dword ptr [BOOTINFO + 40], eax           /* record for the kernel */

    /* Read the MBR (LBA 0) just past the image header buffer. */
    mov ebx, 0
    mov edi, MBR_BUF
    mov ecx, 1
    call ata_read

    cmp word ptr [MBR_BUF + 510], 0x55AA         /* MBR signature */
    jne .L_no_partitions

    /* Walk the four 16-byte MBR entries at 0x1BE. */
    mov esi, MBR_BUF + 0x1BE                     /* entry pointer */
    mov edi, BOOTINFO + 3136                     /* bootinfo slot pointer */
    xor edx, edx                                 /* partition index */
.L_mbr_loop:
    cmp dword ptr [esi + 8], 0                   /* start LBA */
    je .L_mbr_next                               /* empty slot */

    /* Build the flags byte: active marker + role bits. */
    xor bl, bl
    test byte ptr [esi], 0x80
    jz .L_mbr_not_active
    or bl, 0x80                                  /* MOONSHINE_PART_ACTIVE */
.L_mbr_not_active:
    cmp edx, dword ptr [HEADER_BUF + 44]         /* kernel index */
    jne .L_mbr_not_kernel
    or bl, 0x02                                  /* MOONSHINE_PART_KERNEL */
.L_mbr_not_kernel:
    cmp edx, dword ptr [HEADER_BUF + 48]         /* system index */
    jne .L_mbr_not_system
    or bl, 0x04                                  /* MOONSHINE_PART_SYSTEM */
.L_mbr_not_system:
    cmp edx, dword ptr [HEADER_BUF + 52]         /* user index */
    jne .L_mbr_not_user
    or bl, 0x08                                  /* MOONSHINE_PART_USER */
.L_mbr_not_user:

    /* Copy the entry into bootinfo. */
    mov byte ptr [edi], bl                       /* flags */
    mov al, byte ptr [esi + 4]                   /* raw MBR type */
    mov byte ptr [edi + 1], al
    mov word ptr [edi + 2], 0                    /* reserved */
    mov eax, dword ptr [esi + 8]                 /* start LBA */
    mov dword ptr [edi + 4], eax
    mov eax, dword ptr [esi + 12]                /* sector count */
    mov dword ptr [edi + 8], eax
    mov dword ptr [edi + 12], 0                  /* reserved */

.L_mbr_next:
    add esi, 16
    add edi, 16
    inc edx
    cmp edx, 4
    jb .L_mbr_loop

.L_no_partitions:

    /* Zero page tables: PML4 + PDPT + 4 PDs = 6 pages at 0x10000. */
    mov edi, PML4_ADDR
    xor eax, eax
    mov ecx, (6 * 4096) / 4
    rep stosd

    /* PML4[0] -> PDPT */
    mov dword ptr [PML4_ADDR], PDPT_ADDR + 0x03
    mov dword ptr [PML4_ADDR + 4], 0

    /* PDPT[0..3] -> four PDs (each covers 1 GiB) */
    mov edi, PDPT_ADDR
    mov eax, PD_ADDR + 0x03
    mov ecx, 4
.L_fill_pdpt:
    mov dword ptr [edi], eax
    mov dword ptr [edi + 4], 0
    add eax, 0x1000
    add edi, 8
    loop .L_fill_pdpt

    /* 2048 PD entries: identity map 0..4 GiB with 2 MiB pages. */
    mov edi, PD_ADDR
    mov eax, 0x00000083                 /* present | writable | PS */
    mov ecx, 2048
.L_fill_pd:
    mov dword ptr [edi], eax
    mov dword ptr [edi + 4], 0
    add eax, 0x200000
    add edi, 8
    loop .L_fill_pd

    /* Enable PAE. */
    mov eax, cr4
    or eax, 0x20
    mov cr4, eax

    /* Load PML4. */
    mov eax, PML4_ADDR
    mov cr3, eax

    /* Enable long mode (EFER.LME). */
    mov ecx, 0xc0000080
    rdmsr
    or eax, 0x100
    wrmsr

    /* Enable paging + protection (CR0.PG | CR0.PE). */
    mov eax, cr0
    or eax, 0x80000001
    mov cr0, eax

    /* Reload GDT and far-jump into 64-bit mode (selector 0x18). */
    lgdt [gdt_ptr]
    .byte 0xea
    .long lm64
    .word 0x18

.Lerr_header:
    mov esi, offset msg_err_header
    jmp .Lboot_error

.Lata_error:
    mov esi, offset msg_err_ata
    /* fall through */

.Lboot_error:
    push esi
    call serial_puts32
    pop esi
    call vga_puts32
    cli
.Lhalt32:
    hlt
    jmp .Lhalt32

/* ATA PIO read.
 *   EBX = starting LBA (LBA28)
 *   ECX = sector count (1..128)
 *   EDI = destination physical address (flat, ES base 0)
 */
ata_read:
    push eax
    push edx
    push ecx
    call ata_wait_not_busy

    /* Select drive + LBA bits 24..27. */
    mov eax, ebx
    shr eax, 24
    and al, 0x0f
    or al, 0xe0
    mov dx, 0x1f6
    out dx, al

    /* 400 ns delay: read alternate status four times. */
    mov dx, 0x3f6
    in al, dx
    in al, dx
    in al, dx
    in al, dx

    mov eax, ecx                        /* sector count */
    mov dx, 0x1f2
    out dx, al

    mov eax, ebx
    mov dx, 0x1f3
    out dx, al
    shr eax, 8
    mov dx, 0x1f4
    out dx, al
    shr eax, 8
    mov dx, 0x1f5
    out dx, al

    mov dx, 0x1f7
    mov al, 0x20                        /* READ SECTORS */
    out dx, al

.L_ata_sector_loop:
    call ata_wait_drq
    push ecx
    mov dx, 0x1f0
    mov ecx, 256
    cld
    rep insw
    pop ecx
    dec ecx
    jnz .L_ata_sector_loop

    pop ecx
    pop edx
    pop eax
    ret

ata_wait_not_busy:
    push ecx
    mov ecx, 10000000
    mov dx, 0x1f7
.L_ata_wnb_loop:
    in al, dx
    test al, 0x80
    jz .L_ata_wnb_done
    dec ecx
    jnz .L_ata_wnb_loop
    jmp .Lata_error
.L_ata_wnb_done:
    test al, 0x21                       /* ERR | DF */
    jnz .Lata_error
    pop ecx
    ret

ata_wait_drq:
    push ecx
    mov ecx, 10000000
    mov dx, 0x1f7
.L_ata_wd_loop:
    in al, dx
    test al, 0x80
    jnz .L_ata_wd_next
    test al, 0x08                       /* DRQ */
    jnz .L_ata_wd_ready
    test al, 0x21                       /* ERR | DF */
    jnz .Lata_error
.L_ata_wd_next:
    dec ecx
    jnz .L_ata_wd_loop
    jmp .Lata_error
.L_ata_wd_ready:
    pop ecx
    ret

serial_init32:
    mov dx, 0x3f9
    xor al, al
    out dx, al
    mov dx, 0x3fb
    mov al, 0x80
    out dx, al
    mov dx, 0x3f8
    mov al, 0x01
    out dx, al
    mov dx, 0x3f9
    xor al, al
    out dx, al
    mov dx, 0x3fb
    mov al, 0x03
    out dx, al
    mov dx, 0x3fa
    mov al, 0xc7
    out dx, al
    mov dx, 0x3fc
    mov al, 0x0b
    out dx, al
    ret

serial_putc32:
    push eax
    push edx
    mov ah, al
    mov dx, 0x3fd
.L_sp32_wait:
    in al, dx
    test al, 0x20
    jz .L_sp32_wait
    mov dx, 0x3f8
    mov al, ah
    out dx, al
    pop edx
    pop eax
    ret

serial_puts32:
    push eax
    push esi
.L_sps32_loop:
    mov al, byte ptr [esi]
    test al, al
    jz .L_sps32_done
    call serial_putc32
    inc esi
    jmp .L_sps32_loop
.L_sps32_done:
    pop esi
    pop eax
    ret

/* Print to VGA text buffer (row 0, white on red) for local debugging. */
vga_puts32:
    push eax
    push edi
    mov edi, 0xb8000
.L_vga32_loop:
    mov al, byte ptr [esi]
    test al, al
    jz .L_vga32_done
    mov ah, 0x4f
    mov word ptr [edi], ax
    add edi, 2
    inc esi
    jmp .L_vga32_loop
.L_vga32_done:
    pop edi
    pop eax
    ret

/* ------------------------------------------------------------------------- */
/* 64-bit entry                                                              */
/* ------------------------------------------------------------------------- */

.code64
lm64:
    mov ax, 0x20
    mov ds, ax
    mov es, ax
    mov fs, ax
    mov gs, ax
    mov ss, ax
    mov rsp, BOOT_STACK_TOP
    cld
    mov rdi, BOOTINFO
    mov rax, KERNEL_LOAD
    jmp rax

.Lhalt64:
    cli
    hlt
    jmp .Lhalt64

/* ------------------------------------------------------------------------- */
/* Data                                                                      */
/* ------------------------------------------------------------------------- */

.section .rodata
msg_stage2:     .asciz "Moonshine stage 2\r\n"
msg_e820:       .asciz "E820 collected\r\n"
msg_pm32:       .asciz "Protected mode (32-bit)\r\n"
msg_loaded:     .asciz "Kernel loaded, entering long mode\r\n"
msg_err_header: .asciz "Moonshine error: bad or missing kernel header\r\n"
msg_err_ata:    .asciz "Moonshine error: ATA read failed\r\n"

.section .data
.align 8
gdt:
    .quad 0x0000000000000000        /* 0x00 null */
    .quad 0x00cf9a000000ffff        /* 0x08 32-bit code, ring 0 */
    .quad 0x00cf92000000ffff        /* 0x10 data, ring 0 */
    .quad 0x00af9a000000ffff        /* 0x18 64-bit code, ring 0 */
    .quad 0x00cf92000000ffff        /* 0x20 data, ring 0 */
gdt_end:

gdt_ptr:
    .word gdt_end - gdt - 1
    .long gdt

boot_drive:    .byte 0
               .align 4
kernel_size:   .long 0
cur_lba:       .long 0
cur_dest:      .long 0
sectors_left:  .long 0
chunk_count:   .long 0
mode_list_off: .word 0
mode_list_seg: .word 0
vbe_mem_blocks:.word 0
scan_off:      .word 0
cur_mode:      .word 0
best_mode:     .word 0
best_rank:     .byte 0
