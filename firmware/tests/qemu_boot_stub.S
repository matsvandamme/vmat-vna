/* A stand-in for SYSJOINT's Bootloader V2.0 in QEMU, doing only its hand-over
 * (docs/firmware-hardware.md, section 0): check that the word at 0x08010000 looks like a stack
 * pointer, mask interrupts, load that stack pointer and jump to the reset vector at 0x08010004. */
    .syntax unified
    .cpu cortex-m3
    .thumb

    .section .vectors, "a"
    .word 0x20001000
    .word stub_reset + 1

    .text
    .thumb_func
stub_reset:
    ldr r0, =0x08010000
    ldr r1, [r0]
    ldr r2, =0x2FFE0000
    and r3, r1, r2
    ldr r2, =0x20000000
    cmp r3, r2
    bne not_programmed
    cpsid i
    msr msp, r1
    ldr r1, [r0, #4]
    bx r1
not_programmed:
    b not_programmed
