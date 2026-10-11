#include "dma_ring.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <fcntl.h>
#include <sys/mman.h>
#include <sys/time.h>
#include <errno.h>

static inline uint64_t get_time_us(void) {
    struct timeval tv;
    gettimeofday(&tv, NULL);
    return ((uint64_t)tv.tv_sec) * 1000000ULL + (uint64_t)tv.tv_usec;
}

int dma_ring_init(dma_ring_t *ring, size_t num_descs, size_t buf_size) {
    if (!ring) return -EINVAL;
    memset(ring, 0, sizeof(*ring));

    ring->num_descs = (num_descs > 0) ? num_descs : WIFISDR_DEFAULT_NUM_DESCS;
    ring->buf_size  = (buf_size > 0) ? buf_size : WIFISDR_PACKET_SIZE;
    ring->mem_fd    = -1;

    /* Attempt physical hardware mapping via /dev/mem */
    ring->mem_fd = open("/dev/mem", O_RDWR | O_SYNC);
    if (ring->mem_fd >= 0) {
        /* Map AXI DMA registers */
        void *dma_map = mmap(NULL, WIFISDR_DMA_REG_SIZE, PROT_READ | PROT_WRITE,
                             MAP_SHARED, ring->mem_fd, (off_t)WIFISDR_DMA_BASE_ADDR);

        /* Map DMA memory pool */
        size_t total_mem = WIFISDR_BUF_PHYS_OFFSET + (ring->num_descs * ring->buf_size);
        void *mem_map = mmap(NULL, total_mem, PROT_READ | PROT_WRITE,
                             MAP_SHARED, ring->mem_fd, (off_t)WIFISDR_MEM_BASE_ADDR);

        if (dma_map != MAP_FAILED && mem_map != MAP_FAILED) {
            ring->dma_regs = (volatile uint32_t *)dma_map;
            ring->mem_map  = (uint8_t *)mem_map;
            ring->descs    = (volatile axi_dma_desc_t *)(ring->mem_map + WIFISDR_DESC_PHYS_OFFSET);
            ring->is_mock  = false;

            /* Allocate buffer pointers */
            ring->buf_ptrs = (uint8_t **)malloc(ring->num_descs * sizeof(uint8_t *));
            for (size_t i = 0; i < ring->num_descs; i++) {
                ring->buf_ptrs[i] = ring->mem_map + WIFISDR_BUF_PHYS_OFFSET + (i * ring->buf_size);
            }

            /* Initialize Scatter-Gather Descriptor Ring */
            for (size_t i = 0; i < ring->num_descs; i++) {
                size_t next_i = (i + 1) % ring->num_descs;
                uint32_t next_phys = (uint32_t)(WIFISDR_MEM_BASE_ADDR + WIFISDR_DESC_PHYS_OFFSET + (next_i * sizeof(axi_dma_desc_t)));
                uint32_t buf_phys  = (uint32_t)(WIFISDR_MEM_BASE_ADDR + WIFISDR_BUF_PHYS_OFFSET + (i * ring->buf_size));

                ring->descs[i].nxtdesc = next_phys;
                ring->descs[i].nxtdesc_msb = 0;
                ring->descs[i].buffer_address = buf_phys;
                ring->descs[i].buffer_address_msb = 0;
                ring->descs[i].control = (uint32_t)ring->buf_size;
                ring->descs[i].status = 0;
            }
            return 0;
        }

        if (dma_map != MAP_FAILED) munmap(dma_map, WIFISDR_DMA_REG_SIZE);
        if (mem_map != MAP_FAILED) munmap(mem_map, total_mem);
        close(ring->mem_fd);
        ring->mem_fd = -1;
    }

    /* Fallback: Self-Contained Mock Mode for Host Testing */
    ring->is_mock = true;
    ring->mock_storage = (uint8_t *)malloc(ring->buf_size);
    if (!ring->mock_storage) return -ENOMEM;
    ring->mock_seq = 0;
    return 0;
}

int dma_ring_reset(dma_ring_t *ring) {
    if (!ring) return -EINVAL;
    if (ring->is_mock) return 0;

    /* 1. Reset S2MM channel */
    ring->dma_regs[AXI_DMA_S2MM_DMACR / 4] = AXI_DMA_CR_RESET;
    int timeout = 10000;
    while ((ring->dma_regs[AXI_DMA_S2MM_DMACR / 4] & AXI_DMA_CR_RESET) && --timeout) {
        usleep(10);
    }
    if (timeout == 0) return -EIO;

    /* 2. Re-arm and clean all descriptors */
    for (size_t i = 0; i < ring->num_descs; i++) {
        size_t next_i = (i + 1) % ring->num_descs;
        uint32_t next_phys = (uint32_t)(WIFISDR_MEM_BASE_ADDR + WIFISDR_DESC_PHYS_OFFSET +
                                        (next_i * sizeof(axi_dma_desc_t)));
        uint32_t buf_phys  = (uint32_t)(WIFISDR_MEM_BASE_ADDR + WIFISDR_BUF_PHYS_OFFSET +
                                        (i * ring->buf_size));

        ring->descs[i].nxtdesc            = next_phys;
        ring->descs[i].nxtdesc_msb        = 0;
        ring->descs[i].buffer_address     = buf_phys;
        ring->descs[i].buffer_address_msb = 0;
        ring->descs[i].control            = (uint32_t)ring->buf_size;
        ring->descs[i].status             = 0;
    }

    /* 3. Program first descriptor address */
    uint32_t cur_phys = (uint32_t)(WIFISDR_MEM_BASE_ADDR + WIFISDR_DESC_PHYS_OFFSET);
    ring->dma_regs[AXI_DMA_S2MM_CURDESC / 4] = cur_phys;

    /* 4. Start DMA in Cyclic BD mode */
    ring->dma_regs[AXI_DMA_S2MM_DMACR / 4] = AXI_DMA_CR_RS | AXI_DMA_CR_CYCLIC_BD;

    /* 5. Trigger descriptor fetch by writing tail pointer to last descriptor */
    uint32_t tail_phys = (uint32_t)(WIFISDR_MEM_BASE_ADDR + WIFISDR_DESC_PHYS_OFFSET +
                                    ((ring->num_descs - 1) * sizeof(axi_dma_desc_t)));
    ring->dma_regs[AXI_DMA_S2MM_TAILDESC / 4] = tail_phys;

    ring->tail_idx = 0;
    ring->is_running = true;
    return 0;
}

int dma_ring_start(dma_ring_t *ring) {
    if (!ring) return -EINVAL;
    if (ring->is_running) return 0;

    int rc = dma_ring_reset(ring);
    if (rc != 0) return rc;

    ring->is_running = true;
    return 0;
}

int dma_ring_acquire(dma_ring_t *ring, const uint8_t **buf_out, size_t *len_out, int timeout_ms) {
    if (!ring || !buf_out || !len_out) return -EINVAL;
    if (!ring->is_running) return -EPERM;

    if (ring->is_mock) {
        /* Synthesize a valid transmission unit frame */
        uint32_t *p32 = (uint32_t *)ring->mock_storage;
        p32[0] = WIFISDR_FRAME_HEADER_MAGIC | (ring->mock_seq & WIFISDR_FRAME_SEQ_MASK);

        int16_t *iq_samples = (int16_t *)(ring->mock_storage + 4);
        size_t num_pairs = (ring->buf_size - 8) / 4;
        for (size_t i = 0; i < num_pairs; i++) {
            /* Monotonic sawtooth ramp pattern for easy verification */
            iq_samples[2 * i + 0] = (int16_t)((i + ring->mock_seq * 16) & 0x0FFF);
            iq_samples[2 * i + 1] = (int16_t)(((i + ring->mock_seq * 16) ^ 0x0555) & 0x0FFF);
        }

        uint32_t *trailer = (uint32_t *)(ring->mock_storage + ring->buf_size - 4);
        trailer[0] = WIFISDR_FRAME_END_MARKER;

        ring->mock_seq++;
        *buf_out = ring->mock_storage;
        *len_out = ring->buf_size;
        ring->total_packets++;
        ring->total_bytes += ring->buf_size;

        if (timeout_ms > 0) usleep(100);
        return 0;
    }

    /* Physical Hardware Polling with fast user-space spin */
    for (int spin = 0; spin < 25000; spin++) {
        volatile axi_dma_desc_t *d = &ring->descs[ring->tail_idx];
        uint32_t stat = d->status;

        if (stat & AXI_DMA_DESC_STAT_COMPLETED) {
            uint32_t bytes = AXI_DMA_DESC_STAT_BYTES(stat);
            *buf_out = ring->buf_ptrs[ring->tail_idx];
            *len_out = (bytes > 0 && bytes <= ring->buf_size) ? bytes : ring->buf_size;
            ring->total_packets++;
            ring->total_bytes += *len_out;
            return 0;
        }
        __asm__ volatile("" ::: "memory");
    }

    uint64_t start_us = get_time_us();
    while (1) {
        volatile axi_dma_desc_t *d = &ring->descs[ring->tail_idx];
        uint32_t stat = d->status;

        if (stat & AXI_DMA_DESC_STAT_COMPLETED) {
            uint32_t bytes = AXI_DMA_DESC_STAT_BYTES(stat);
            *buf_out = ring->buf_ptrs[ring->tail_idx];
            *len_out = (bytes > 0 && bytes <= ring->buf_size) ? bytes : ring->buf_size;
            ring->total_packets++;
            ring->total_bytes += *len_out;
            return 0;
        }

        if (timeout_ms == 0) return -EAGAIN;
        uint64_t elapsed_us = get_time_us() - start_us;
        if (elapsed_us >= (uint64_t)timeout_ms * 1000ULL) {
            if (!ring->is_mock && ring->dma_regs) {
                uint32_t dmasr = ring->dma_regs[AXI_DMA_S2MM_DMASR / 4];
                if (dmasr & (AXI_DMA_SR_HALTED | AXI_DMA_SR_IDLE | AXI_DMA_SR_DMAINT_ERR | AXI_DMA_SR_DMASLV_ERR | AXI_DMA_SR_DMADEC_ERR)) {
                    /* Hardware exhausted ring buffer descriptors or halted; recover cleanly */
                    dma_ring_reset(ring);
                    return -EAGAIN;
                }
            }
            return -ETIMEDOUT;
        }
        usleep(10);
    }
}

int dma_ring_release(dma_ring_t *ring) {
    if (!ring) return -EINVAL;
    if (ring->is_mock) return 0;

    volatile axi_dma_desc_t *d = &ring->descs[ring->tail_idx];
    d->status = 0;
    d->control = (uint32_t)ring->buf_size;

    /* Advance hardware TAILDESC to re-arm this descriptor for DMA reuse */
    uint32_t tail_phys = (uint32_t)(WIFISDR_MEM_BASE_ADDR + WIFISDR_DESC_PHYS_OFFSET +
                                    (ring->tail_idx * sizeof(axi_dma_desc_t)));
    ring->dma_regs[AXI_DMA_S2MM_TAILDESC / 4] = tail_phys;

    ring->tail_idx = (ring->tail_idx + 1) % ring->num_descs;
    return 0;
}

int dma_ring_stop(dma_ring_t *ring) {
    if (!ring) return -EINVAL;
    if (!ring->is_running) return 0;

    if (!ring->is_mock && ring->dma_regs) {
        ring->dma_regs[AXI_DMA_S2MM_DMACR / 4] &= ~AXI_DMA_CR_RS;
    }
    ring->is_running = false;
    return 0;
}

void dma_ring_close(dma_ring_t *ring) {
    if (!ring) return;
    dma_ring_stop(ring);

    if (!ring->is_mock) {
        if (ring->buf_ptrs) {
            free(ring->buf_ptrs);
            ring->buf_ptrs = NULL;
        }
        if (ring->mem_map) {
            size_t total_mem = WIFISDR_BUF_PHYS_OFFSET + (ring->num_descs * ring->buf_size);
            munmap(ring->mem_map, total_mem);
            ring->mem_map = NULL;
        }
        if (ring->dma_regs) {
            munmap((void *)ring->dma_regs, WIFISDR_DMA_REG_SIZE);
            ring->dma_regs = NULL;
        }
        if (ring->mem_fd >= 0) {
            close(ring->mem_fd);
            ring->mem_fd = -1;
        }
    } else {
        if (ring->mock_storage) {
            free(ring->mock_storage);
            ring->mock_storage = NULL;
        }
    }
}

void dma_ring_get_stats(const dma_ring_t *ring, uint64_t *rx_packets, uint64_t *rx_bytes, uint64_t *overruns) {
    if (!ring) return;
    if (rx_packets) *rx_packets = ring->total_packets;
    if (rx_bytes) *rx_bytes = ring->total_bytes;
    if (overruns) *overruns = ring->overruns;
}
