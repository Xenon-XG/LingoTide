#include "CTinglan.h"
#include <algorithm>
#include <atomic>
#include <cstdio>
#include <cstring>
#include <memory>
#include <vector>
#ifdef __APPLE__
#include <CommonCrypto/CommonDigest.h>
#else
#include <openssl/evp.h>
#endif

int32_t tl_sha256(const char *path, uint8_t *out) {
    if (!path || !out) return 0;
    std::unique_ptr<FILE, decltype(&std::fclose)> file(std::fopen(path, "rb"), std::fclose);
    if (!file) return 0;
#ifdef __APPLE__
    CC_SHA256_CTX ctx;
    if (CC_SHA256_Init(&ctx) != 1) return 0;
#else
    std::unique_ptr<EVP_MD_CTX, decltype(&EVP_MD_CTX_free)> ctx(EVP_MD_CTX_new(), EVP_MD_CTX_free);
    if (!ctx || EVP_DigestInit_ex(ctx.get(), EVP_sha256(), nullptr) != 1) return 0;
#endif
    unsigned char block[32768];
    while (size_t n = std::fread(block, 1, sizeof block, file.get())) {
#ifdef __APPLE__
        if (CC_SHA256_Update(&ctx, block, static_cast<CC_LONG>(n)) != 1) return 0;
#else
        if (EVP_DigestUpdate(ctx.get(), block, n) != 1) return 0;
#endif
    }
    if (std::ferror(file.get())) return 0;
#ifdef __APPLE__
    return CC_SHA256_Final(out, &ctx) == 1;
#else
    return EVP_DigestFinal_ex(ctx.get(), out, nullptr) == 1;
#endif
}

struct TLRing {
    const int channels, capacity;
    std::vector<float> samples;
    alignas(64) std::atomic<uint64_t> head{0};
    alignas(64) std::atomic<uint64_t> tail{0};
    alignas(64) std::atomic<uint64_t> lost{0};
    TLRing(int n, int size): channels(n), capacity(size), samples(size_t(n) * size) {}
};
static_assert(std::atomic<uint64_t>::is_always_lock_free, "Requires 64-bit atomics");
TLRing *tl_ring_open(int32_t channels, int32_t size) {
    if (channels < 1 || channels > 32 || size < 1 || size > 768000) return nullptr;
    try { return new TLRing(channels, size); } catch (...) { return nullptr; }
}
int32_t tl_ring_push(TLRing *q, const float *const *planes, int32_t n, int32_t frames, int32_t stride) {
    if (!q || !planes || frames < 1) return 0;
    const auto w = q->head.load(std::memory_order_relaxed);
    const auto r = q->tail.load(std::memory_order_acquire);
    if (n != q->channels || stride < 1 || w - r + frames > uint64_t(q->capacity)) {
        q->lost.fetch_add(frames, std::memory_order_relaxed);
        return 0;
    }
    const int offset = int(w % q->capacity);
    const int first = std::min(frames, q->capacity - offset);
    for (int c = 0; c < n; ++c) {
        auto p = planes[c];
        if (!p) { q->lost.fetch_add(frames, std::memory_order_relaxed); return 0; }
        auto dst = q->samples.data() + c*q->capacity;
        if (stride == 1) {
            std::memcpy(dst+offset, p, first*sizeof(float));
            std::memcpy(dst, p+first, (frames-first)*sizeof(float));
        } else {
            for (int i = 0; i < first; ++i) dst[offset+i] = p[i*stride];
            for (int i = first; i < frames; ++i) dst[i-first] = p[i*stride];
        }
    }
    q->head.store(w+frames, std::memory_order_release);
    return 1;
}
int32_t tl_ring_pop(TLRing *q, float *out, int32_t maxFrames) {
    if (!q || !out || maxFrames < 1) return 0;
    const auto r = q->tail.load(std::memory_order_relaxed);
    const auto w = q->head.load(std::memory_order_acquire);
    const int count = int(std::min<uint64_t>(maxFrames, w-r));
    if (!count) return 0;
    const int offset = int(r % q->capacity);
    const int first = std::min(count, q->capacity - offset);
    for (int c = 0; c < q->channels; ++c) {
        auto src = q->samples.data() + c*q->capacity;
        auto dst = out + c*maxFrames;
        std::memcpy(dst, src+offset, first*sizeof(float));
        std::memcpy(dst+first, src, (count-first)*sizeof(float));
    }
    q->tail.store(r+count, std::memory_order_release);
    return count;
}
uint64_t tl_ring_lost(TLRing *q) { return q ? q->lost.load(std::memory_order_relaxed) : 0; }
void tl_ring_close(TLRing *q) { delete q; }
