/* Moonshine stage 1 (MBR, 512 bytes)
 *
 * Loaded by the BIOS at 0x7c00. Loads stage 2 (31 sectors from LBA 1) to
 * 0x8000 using the BIOS extended disk read service, then jumps to it.
 * The boot drive number is left in DL.
 */

.code16
.intel_syntax noprefix
.section .text
.global _start

.equ STAGE2_LBA,      1
.equ STAGE2_SECTORS,  31
.equ STAGE2_ADDR,     0x8000

_start:
    cli
    cld
    xor ax, ax
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov sp, 0x7c00
    sti

    mov byte ptr [boot_drive], dl
    mov si, offset msg_boot
    call print

    /* Require BIOS INT 13h extensions (LBA reads). */
    mov ah, 0x41
    mov bx, 0x55aa
    mov dl, byte ptr [boot_drive]
    int 0x13
    jc disk_error
    cmp bx, 0xaa55
    jne disk_error

    mov ah, 0x42
    mov dl, byte ptr [boot_drive]
    mov si, offset dap
    int 0x13
    jc disk_error

    mov dl, byte ptr [boot_drive]
    /* Far jump 0x0000:0x8000 without relying on assembler mnemonic quirks. */
    .byte 0xea
    .word STAGE2_ADDR
    .word 0x0000

disk_error:
    mov si, offset msg_err
    call print
.halt:
    cli
    hlt
    jmp .halt

/* Print a NUL-terminated string in DS:SI via BIOS teletype. */
print:
    push ax
    push bx
    mov ah, 0x0e
    mov bx, 0x0007
.next:
    lodsb
    test al, al
    jz .done
    int 0x10
    jmp .next
.done:
    pop bx
    pop ax
    ret

msg_boot: .asciz "Moonshine\r\n"
msg_err:  .asciz "Moonshine: disk error\r\n"

boot_drive: .byte 0

.align 4
dap:
    .byte 0x10                 /* size of DAP */
    .byte 0
    .word STAGE2_SECTORS       /* sector count */
    .word STAGE2_ADDR          /* destination offset */
    .word 0x0000               /* destination segment */
    .long STAGE2_LBA           /* LBA low */
    .long 0                    /* LBA high */

.org 510
.word 0xaa55
