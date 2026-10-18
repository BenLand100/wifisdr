#ifndef WIFISDR_HW_H
#define WIFISDR_HW_H

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/* =============================================================================
 * Physical Memory & Register Base Addresses (MicroZed Zynq-7000)
 * =============================================================================
 */
#define WIFISDR_CTRL_BASE_ADDR      0x43C00000ULL
#define WIFISDR_CTRL_REG_SIZE       0x00010000ULL  /* 64 KiB */

#define WIFISDR_DMA_BASE_ADDR       0x40400000ULL
#define WIFISDR_DMA_REG_SIZE        0x00010000ULL  /* 64 KiB */

#define WIFISDR_MEM_BASE_ADDR       0x30000000ULL  /* 256 MiB Reserved Region */
#define WIFISDR_MEM_SIZE            0x10000000ULL  /* 256 MiB */

#define WIFISDR_DESC_PHYS_OFFSET    0x00000000ULL  /* First 64 KiB for SG Descriptors */
#define WIFISDR_BUF_PHYS_OFFSET     0x00010000ULL  /* Payload Ring starts at 64 KiB */

/* =============================================================================
 * WiFiSDR Link Protocol & Frame Constants
 * =============================================================================
 */
#define WIFISDR_FRAME_HEADER_MAGIC  0xA55A0000U
#define WIFISDR_FRAME_HEADER_MASK   0xFFFF0000U
#define WIFISDR_FRAME_SEQ_MASK      0x0000FFFFU

#define WIFISDR_FRAME_END_MARKER    0x55AA55AAU

#define WIFISDR_SIMD_UNITS_PER_FRAME 1024U
#define WIFISDR_SAMPLES_PER_UNIT    16U
#define WIFISDR_BYTES_PER_SAMPLE    4U             /* 2 Bytes I (16-bit) + 2 Bytes Q (16-bit) */
#define WIFISDR_SAMPLES_PER_FRAME   (WIFISDR_SIMD_UNITS_PER_FRAME * WIFISDR_SAMPLES_PER_UNIT) /* 16384 */

/* Frame size:
 *   16,384 samples * 4 bytes ({Q[15:0], I[15:0]})
 * Total DMA packet size = 65,536 bytes (64 KiB)
 */
#define WIFISDR_PACKET_SIZE         65536U
#define WIFISDR_DEFAULT_NUM_DESCS   1024U          /* 1024 * 65,536 B = 67.11 MB buffer */

/* =============================================================================
 * WiFiSDR Control Registers (0x43C00000)
 * =============================================================================
 */
#define WIFISDR_REG_CR              0x00U  /* Control Register */
#define WIFISDR_REG_SR              0x04U  /* Status Register */
#define WIFISDR_REG_FRAME_CNT       0x08U  /* Frame Counter */
#define WIFISDR_REG_SEQ_ID          0x0CU  /* Sequence ID of Last Frame */
#define WIFISDR_REG_RAW_PINS        0x10U  /* Live 16-Bit Pin Register {Lane1, Lane0} */
#define WIFISDR_REG_REORDER_DIAG    0x14U  /* Reorder {lost[15:0], discarded[15:0]} */
#define WIFISDR_REG_LINK_ERRS       0x18U  /* Link errors {l1_framing, l0_framing, l1_csum, l0_csum} */
#define WIFISDR_REG_FIFO_DIAG       0x1CU  /* FIFO status {overflow, drop_count[23:0]} */
#define WIFISDR_REG_PHASE_CTRL      0x20U  /* Phase Shift: W: [0]=step, [1]=inc/dec, [2]=rst; R: [15:0]=steps, [16]=busy */
#define WIFISDR_REG_DATA_LATE       0x24U  /* Data late edge select: [7:0]=Lane 0, [15:8]=Lane 1 */
#define WIFISDR_REG_PIN_ERR         0x28U  /* Marker bit errors: W: [2:0]=pin, [3]=lane; R: [31:0]=error count */
#define WIFISDR_REG_END_ERR         0x2CU  /* End marker errors: [15:0]=Lane 0, [31:16]=Lane 1 */

/* Control Register Bits */
#define WIFISDR_CR_TEST_MODE_EN     (1U << 0)
#define WIFISDR_CR_TEST_MODE_SHIFT  1U
#define WIFISDR_CR_TEST_MODE_MASK   (0x3U << WIFISDR_CR_TEST_MODE_SHIFT)
#define WIFISDR_CR_ESP_RST_N        (1U << 4)   /* 1 = Release Reset (running), 0 = Assert Reset (held down) */
#define WIFISDR_CR_ESP_BOOT_N       (1U << 5)   /* 1 = Normal Run, 0 = ROM Bootloader / Download Mode */
#define WIFISDR_CR_RATE_DIV_SHIFT   8U
#define WIFISDR_CR_RATE_DIV_MASK    (0xFFU << WIFISDR_CR_RATE_DIV_SHIFT)
#define WIFISDR_CR_DECIM_SHIFT      16U
#define WIFISDR_CR_DECIM_MASK       (0xFFU << WIFISDR_CR_DECIM_SHIFT)
#define WIFISDR_CR_SOFT_RESET       (1U << 31)

/* Test Pattern Modes */
typedef enum {
    WIFISDR_MODE_LIVE     = 0,
    WIFISDR_MODE_RAMP     = 1,
    WIFISDR_MODE_CW_TONE  = 2,
    WIFISDR_MODE_PRBS     = 3
} wifisdr_test_mode_t;

/* Status Register Bits */
#define WIFISDR_SR_PLL_LOCKED       (1U << 0)
#define WIFISDR_SR_CRC_MISMATCH     (1U << 1)
#define WIFISDR_SR_FRAME_ACTIVE     (1U << 2)

/* =============================================================================
 * AXI DMA Register Offsets (0x40400000)
 * =============================================================================
 */
#define AXI_DMA_S2MM_DMACR          0x30U  /* S2MM DMA Control */
#define AXI_DMA_S2MM_DMASR          0x34U  /* S2MM DMA Status */
#define AXI_DMA_S2MM_CURDESC        0x38U  /* S2MM Current Descriptor */
#define AXI_DMA_S2MM_CURDESC_MSB    0x3CU  /* S2MM Current Descriptor MSB */
#define AXI_DMA_S2MM_TAILDESC       0x40U  /* S2MM Tail Descriptor */
#define AXI_DMA_S2MM_TAILDESC_MSB   0x44U  /* S2MM Tail Descriptor MSB */

/* AXI DMA Control Register Bits */
#define AXI_DMA_CR_RS               (1U << 0)   /* Run/Stop: 1 = Run, 0 = Stop */
#define AXI_DMA_CR_RESET            (1U << 2)   /* Reset DMA Engine */
#define AXI_DMA_CR_CYCLIC_BD        (1U << 4)   /* Cyclic BD Enable */
#define AXI_DMA_CR_IOC_IRQEN        (1U << 12)  /* Interrupt On Complete Enable */
#define AXI_DMA_CR_ERR_IRQEN        (1U << 14)  /* Error Interrupt Enable */

/* AXI DMA Status Register Bits */
#define AXI_DMA_SR_HALTED           (1U << 0)   /* DMA Halted */
#define AXI_DMA_SR_IDLE             (1U << 1)   /* DMA Idle */
#define AXI_DMA_SR_SGINCLD          (1U << 3)   /* Scatter Gather Enabled */
#define AXI_DMA_SR_DMAINT_ERR       (1U << 4)   /* DMA Internal Error */
#define AXI_DMA_SR_DMASLV_ERR       (1U << 5)   /* DMA Slave Error */
#define AXI_DMA_SR_DMADEC_ERR       (1U << 6)   /* DMA Decode Error */
#define AXI_DMA_SR_IOC_IRQ          (1U << 12)  /* Interrupt On Complete Status */
#define AXI_DMA_SR_ERR_IRQ          (1U << 14)  /* Error Interrupt Status */

/* =============================================================================
 * AXI DMA Scatter-Gather Descriptor (64-byte aligned)
 * =============================================================================
 */
typedef struct __attribute__((packed, aligned(64))) {
    uint32_t nxtdesc;            /* 0x00: Physical address of next descriptor */
    uint32_t nxtdesc_msb;        /* 0x04: Upper 32-bit next descriptor */
    uint32_t buffer_address;     /* 0x08: Physical target buffer address */
    uint32_t buffer_address_msb; /* 0x0C: Upper 32-bit buffer address */
    uint32_t reserved0[2];       /* 0x10 - 0x14 */
    uint32_t control;            /* 0x18: Buffer length (bytes) */
    uint32_t status;             /* 0x1C: Transferred length & status flags */
    uint32_t app[5];             /* 0x20 - 0x30: App-specific fields */
    uint32_t reserved1[3];       /* 0x34 - 0x3C: Pad to 64 bytes */
} axi_dma_desc_t;

#define AXI_DMA_DESC_STAT_COMPLETED (1U << 31)
#define AXI_DMA_DESC_STAT_EOF       (1U << 26)
#define AXI_DMA_DESC_STAT_SOF       (1U << 27)
#define AXI_DMA_DESC_STAT_RX_ERR    (1U << 28)
#define AXI_DMA_DESC_STAT_BYTES(s)  ((s) & 0x7FFFFFU)

#ifdef __cplusplus
}
#endif

#endif /* WIFISDR_HW_H */
