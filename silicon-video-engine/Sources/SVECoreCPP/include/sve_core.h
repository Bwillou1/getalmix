#ifndef SVE_CORE_H
#define SVE_CORE_H

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

// -----------------------------------------------------------------------------
// 1. ARM64 NEON SIMD Fast Luma / Scene-Cut Kernels (compiled with -O3 -mcpu=apple-m4)
// -----------------------------------------------------------------------------

/// Computes exact Sum of Absolute Differences (SAD) between two NV12/P010 8-bit Y-planes
/// using 128-bit ARM64 NEON (`vabdq_u8`). Returns average per-pixel delta (0.0 .. 1.0).
float sve_neon_sad_luma(const uint8_t* planeA, const uint8_t* planeB, size_t byteCount);

/// Computes mean, min, and max luma (0..255) on an 8-bit Y-plane using ARM64 NEON.
void sve_neon_luma_stats(const uint8_t* planeY, size_t byteCount, float* outMean, uint8_t* outMin, uint8_t* outMax);

// -----------------------------------------------------------------------------
// 2. Lock-Free Single-Producer / Single-Consumer (SPSC) Ring Buffer (C++20 std::atomic)
// -----------------------------------------------------------------------------

typedef struct SVERingBuffer SVERingBuffer;

/// Creates a cache-line padded lock-free SPSC ring buffer storing `capacity` fixed-size slots.
SVERingBuffer* sve_ring_create(size_t capacity, size_t slotSize);
void sve_ring_destroy(SVERingBuffer* rb);

/// Non-blocking push. Returns 1 on success, 0 if full.
int sve_ring_push(SVERingBuffer* rb, const void* data, size_t size);

/// Non-blocking pop. Returns 1 on success, 0 if empty.
int sve_ring_pop(SVERingBuffer* rb, void* outData, size_t maxSize);

/// Runs a pure C++20 lock-free SPSC throughput self-test (returns operations per second).
double sve_ring_benchmark(size_t iterations);

#ifdef __cplusplus
}
#endif

#endif // SVE_CORE_H
