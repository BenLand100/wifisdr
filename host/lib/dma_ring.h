#ifndef DMA_RING_H
#define DMA_RING_H

#include "wifisdr_hw.h"
#include <stdbool.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    int mem_fd;
    volatile uint32_t *dma_regs;
    uint8_t *mem_map;
    volatile axi_dma_desc_t *descs;
    uint8_t **buf_ptrs;

    size_t num_descs;
    size_t buf_size;

    size_t tail_idx;
    bool is_running;
    bool is_mock;

    /* Diagnostic counters */
    uint64_t total_packets;
    uint64_t total_bytes;
    uint64_t overruns;

    /* Mock generator state */
    uint32_t mock_seq;
    uint8_t *mock_storage;
} dma_ring_t;

/**
 * Initialize DMA ring buffer and map hardware registers.
 * If num_descs == 0, defaults to WIFISDR_DEFAULT_NUM_DESCS.
 * If buf_size == 0, defaults to WIFISDR_PACKET_SIZE.
 */
int dma_ring_init(dma_ring_t *ring, size_t num_descs, size_t buf_size);

/**
 * Start cyclic S2MM DMA transfer.
 */
int dma_ring_start(dma_ring_t *ring);

/**
 * Reset and re-arm DMA ring descriptors after an overrun or stall.
 */
int dma_ring_reset(dma_ring_t *ring);

/**
 * Acquire next completed DMA buffer from the ring.
 * Non-blocking if timeout_ms == 0, or waits up to timeout_ms.
 * Returns 0 on success, -EAGAIN on timeout/no data, or negative error code.
 */
int dma_ring_acquire(dma_ring_t *ring, const uint8_t **buf_out, size_t *len_out, int timeout_ms);

/**
 * Release currently acquired buffer back to hardware DMA engine.
 */
int dma_ring_release(dma_ring_t *ring);

/**
 * Stop DMA transfer cleanly.
 */
int dma_ring_stop(dma_ring_t *ring);

/**
 * Free resources and unmap memory.
 */
void dma_ring_close(dma_ring_t *ring);

/**
 * Read transfer statistics.
 */
void dma_ring_get_stats(const dma_ring_t *ring, uint64_t *rx_packets, uint64_t *rx_bytes, uint64_t *overruns);

#ifdef __cplusplus
}
#endif

#endif /* DMA_RING_H */
