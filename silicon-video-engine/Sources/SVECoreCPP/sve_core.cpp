#include "sve_core.h"

#include <atomic>
#include <cstring>
#include <cstdlib>
#include <chrono>
#include <algorithm>

#if defined(__ARM_NEON) || defined(__ARM_NEON__)
#include <arm_neon.h>
#define SVE_HAS_NEON 1
#else
#define SVE_HAS_NEON 0
#endif

// -----------------------------------------------------------------------------
// 1. ARM64 NEON SIMD Kernels
// -----------------------------------------------------------------------------

extern "C" float sve_neon_sad_luma(const uint8_t* planeA, const uint8_t* planeB, size_t byteCount) {
    if (!planeA || !planeB || byteCount == 0) return 0.0f;

    uint64_t totalDiff = 0;
    size_t i = 0;

#if SVE_HAS_NEON
    uint32x4_t acc = vdupq_n_u32(0);
    // Process 16 bytes per loop iteration using 128-bit NEON registers
    const size_t vecLimit = byteCount & ~static_cast<size_t>(15);
    size_t flushCounter = 0;
    for (; i < vecLimit; i += 16) {
        uint8x16_t a = vld1q_u8(planeA + i);
        uint8x16_t b = vld1q_u8(planeB + i);
        uint8x16_t diff = vabdq_u8(a, b);
        acc = vpadalq_u16(acc, vpaddlq_u8(diff));
        if (++flushCounter == 65536) {
            totalDiff += vaddvq_u32(acc);
            acc = vdupq_n_u32(0);
            flushCounter = 0;
        }
    }
    totalDiff += vaddvq_u32(acc);
#endif

    for (; i < byteCount; ++i) {
        int d = static_cast<int>(planeA[i]) - static_cast<int>(planeB[i]);
        totalDiff += static_cast<uint64_t>(d < 0 ? -d : d);
    }

    return static_cast<float>(totalDiff) / (static_cast<float>(byteCount) * 255.0f);
}

extern "C" void sve_neon_luma_stats(const uint8_t* planeY, size_t byteCount, float* outMean, uint8_t* outMin, uint8_t* outMax) {
    if (!planeY || byteCount == 0) {
        if (outMean) *outMean = 0.0f;
        if (outMin) *outMin = 0;
        if (outMax) *outMax = 0;
        return;
    }

    uint64_t sum = 0;
    uint8_t minV = 255;
    uint8_t maxV = 0;
    size_t i = 0;

#if SVE_HAS_NEON
    uint32x4_t acc = vdupq_n_u32(0);
    uint8x16_t vMin = vdupq_n_u8(255);
    uint8x16_t vMax = vdupq_n_u8(0);
    const size_t vecLimit = byteCount & ~static_cast<size_t>(15);
    size_t flushCounter = 0;
    for (; i < vecLimit; i += 16) {
        uint8x16_t v = vld1q_u8(planeY + i);
        vMin = vminq_u8(vMin, v);
        vMax = vmaxq_u8(vMax, v);
        acc = vpadalq_u16(acc, vpaddlq_u8(v));
        if (++flushCounter == 65536) {
            sum += vaddvq_u32(acc);
            acc = vdupq_n_u32(0);
            flushCounter = 0;
        }
    }
    sum += vaddvq_u32(acc);
    minV = vminvq_u8(vMin);
    maxV = vmaxvq_u8(vMax);
#endif

    for (; i < byteCount; ++i) {
        uint8_t p = planeY[i];
        sum += p;
        if (p < minV) minV = p;
        if (p > maxV) maxV = p;
    }

    if (outMean) *outMean = static_cast<float>(sum) / static_cast<float>(byteCount);
    if (outMin) *outMin = minV;
    if (outMax) *outMax = maxV;
}

// -----------------------------------------------------------------------------
// 2. Cache-Line Padded Lock-Free SPSC Ring Buffer (C++20 std::atomic)
// -----------------------------------------------------------------------------

struct alignas(64) SVERingBuffer {
    size_t capacity;
    size_t mask;
    size_t slotSize;
    uint8_t* storage;

    alignas(64) std::atomic<size_t> head{0}; // producer writes here
    alignas(64) std::atomic<size_t> tail{0}; // consumer reads here
};

static size_t nextPowerOfTwo(size_t v) {
    size_t p = 1;
    while (p < v) p <<= 1;
    return p;
}

extern "C" SVERingBuffer* sve_ring_create(size_t capacity, size_t slotSize) {
    if (capacity < 2 || slotSize == 0) return nullptr;
    size_t cap = nextPowerOfTwo(capacity);
    auto* rb = new SVERingBuffer();
    rb->capacity = cap;
    rb->mask = cap - 1;
    rb->slotSize = slotSize;
    rb->storage = static_cast<uint8_t*>(std::aligned_alloc(64, cap * slotSize));
    if (!rb->storage) {
        delete rb;
        return nullptr;
    }
    std::memset(rb->storage, 0, cap * slotSize);
    return rb;
}

extern "C" void sve_ring_destroy(SVERingBuffer* rb) {
    if (!rb) return;
    if (rb->storage) std::free(rb->storage);
    delete rb;
}

extern "C" int sve_ring_push(SVERingBuffer* rb, const void* data, size_t size) {
    if (!rb || !data || size > rb->slotSize) return 0;
    const size_t h = rb->head.load(std::memory_order_relaxed);
    const size_t next = (h + 1) & rb->mask;
    if (next == rb->tail.load(std::memory_order_acquire)) {
        return 0; // full
    }
    std::memcpy(rb->storage + (h * rb->slotSize), data, size);
    rb->head.store(next, std::memory_order_release);
    return 1;
}

extern "C" int sve_ring_pop(SVERingBuffer* rb, void* outData, size_t maxSize) {
    if (!rb || !outData) return 0;
    const size_t t = rb->tail.load(std::memory_order_relaxed);
    if (t == rb->head.load(std::memory_order_acquire)) {
        return 0; // empty
    }
    const size_t copyBytes = std::min(maxSize, rb->slotSize);
    std::memcpy(outData, rb->storage + (t * rb->slotSize), copyBytes);
    rb->tail.store((t + 1) & rb->mask, std::memory_order_release);
    return 1;
}

extern "C" double sve_ring_benchmark(size_t iterations) {
    auto* rb = sve_ring_create(1024, 64);
    if (!rb) return 0.0;
    uint8_t inSlot[64]{};
    uint8_t outSlot[64]{};
    inSlot[0] = 42;

    auto t0 = std::chrono::steady_clock::now();
    for (size_t i = 0; i < iterations; ++i) {
        inSlot[1] = static_cast<uint8_t>(i & 0xFF);
        sve_ring_push(rb, inSlot, 64);
        sve_ring_pop(rb, outSlot, 64);
    }
    auto t1 = std::chrono::steady_clock::now();
    sve_ring_destroy(rb);

    double sec = std::chrono::duration<double>(t1 - t0).count();
    return static_cast<double>(iterations) / std::max(sec, 1e-9);
}
