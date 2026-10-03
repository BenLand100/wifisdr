/*
 * WiFiSDR: Memory Linker Script for ESP32-S3 Dual-Core Bare-Metal Firmware
 *
 * Prevents SRAM bank contention between Core 0 and Core 1:
 *   - Core 0 runs its timed transmit kernel and main code from 0x40380000 (Bank 0)
 *   - Core 1 runs its timed transmit kernel from 0x40378000 (Bank 1)
 *   - Stacks and shared variables reside in 0x3FCA0000 - 0x3FCAFFFF
 *   - Rotating hardware capture buffers occupy 0x3FCB0000 - 0x3FCEFFFF (256 KiB)
 */

ENTRY(core0_start)

MEMORY {
    vectors    (RX) : ORIGIN = 0x40374000, LENGTH = 0x4000   /* 16 KiB */
    core1_code (RX) : ORIGIN = 0x40378000, LENGTH = 0x8000   /* 32 KiB */
    core0_code (RX) : ORIGIN = 0x40380000, LENGTH = 0x10000  /* 64 KiB */
    data_ram   (RW) : ORIGIN = 0x3FCA0000, LENGTH = 0x2000   /* 8 KiB */
    work_ram   (RW) : ORIGIN = 0x3FCA2000, LENGTH = 0xE000   /* 56 KiB */
    capture_ram(RW) : ORIGIN = 0x3FCB0000, LENGTH = 0x40000  /* 256 KiB: 4x 64 KiB buffers */
}

SECTIONS {
    .vectors : ALIGN(1024) {
        KEEP(*(.vectors))
        KEEP(*(.WindowVectors.text))
        KEEP(*(.Level2InterruptVector.text))
        KEEP(*(.Level3InterruptVector.text))
        KEEP(*(.Level4InterruptVector.text))
        KEEP(*(.Level5InterruptVector.text))
        KEEP(*(.DebugExceptionVector.text))
        KEEP(*(.NMIExceptionVector.text))
        KEEP(*(.KernelExceptionVector.text))
        KEEP(*(.UserExceptionVector.text))
        KEEP(*(.DoubleExceptionVector.text))
    } > vectors

    /* Core 1 Isolated Instruction Memory */
    .core1_text : ALIGN(16) {
        _core1_text_start = .;
        *(.core1_text*)
        *(.tx_lane1*)
        _core1_text_end = .;
    } > core1_code

    /* Core 0 Instruction Memory */
    .core0_text : ALIGN(16) {
        _core0_text_start = .;
        *(.core0_start*)
        *(.text*)
        *(.tx_lane0*)
        *(.rodata*)
        *(.literal*)
        _core0_text_end = .;
    } > core0_code

    /* Initialized Data */
    .data : ALIGN(16) {
        _data_start = .;
        *(.data*)
        _data_end = .;
    } > data_ram

    /* Uninitialized Data (BSS) & Stack */
    .bss : ALIGN(16) {
        _bss_start = .;
        *(.bss*)
        *(COMMON)
        _bss_end = .;
        . = ALIGN(16);
        _stack_bottom_core0 = .;
        . += 0x2000; /* 8 KiB Core 0 Stack */
        _stack_top_core0 = .;
        _stack_bottom_core1 = .;
        . += 0x2000; /* 8 KiB Core 1 Stack */
        _stack_top_core1 = .;
    } > work_ram

    /* Hardware Capture Buffer Reservation */
    .capture_buffers (NOLOAD) : ALIGN(65536) {
        _capture_buffers_start = .;
        . += 0x40000;
        _capture_buffers_end = .;
    } > capture_ram
}
