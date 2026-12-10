/*
 * Freestanding ARM64 self-decompressing kernel runtime (XZ / Zstd).
 */

#include <stddef.h>
#include <stdint.h>

#ifdef ZBOOT_ALGO_XZ
#include "xz.h"
#elif defined(ZBOOT_ALGO_ZSTD)
#include "zstd.h"
#else
#error "Define either ZBOOT_ALGO_XZ or ZBOOT_ALGO_ZSTD"
#endif

/* ---- Freestanding bump allocator (16-byte aligned, discarded after boot) ---- */

static uint8_t *g_heap_cur;
static uint8_t *g_heap_end;

static void heap_init(void *base, size_t size)
{
    uintptr_t aligned = ((uintptr_t)base + 15u) & ~(uintptr_t)15u;
    uintptr_t end = (uintptr_t)base + size;
    g_heap_cur = (uint8_t *)aligned;
    g_heap_end = (aligned < end) ? (uint8_t *)end : (uint8_t *)aligned;
}

#ifndef ZBOOT_HOST_TEST
void *malloc(size_t size)
{
    if (size == 0)
        size = 1;
    size = (size + 15u) & ~(size_t)15u;
    if ((size_t)(g_heap_end - g_heap_cur) < size)
        return NULL;
    void *p = g_heap_cur;
    g_heap_cur += size;
    return p;
}

void *memset(void *dst, int c, size_t n);

void *calloc(size_t nmemb, size_t size)
{
    if (nmemb != 0 && size > ((size_t)-1) / nmemb)
        return NULL;
    size_t total = nmemb * size;
    void *p = malloc(total);
    if (p)
        memset(p, 0, total);
    return p;
}

void free(void *ptr)
{
    (void)ptr;
}

/* ---- Strict-alignment-safe freestanding libc memory primitives ---- */

void *memcpy(void *dst, const void *src, size_t n)
{
    uint8_t *d = (uint8_t *)dst;
    const uint8_t *s = (const uint8_t *)src;

    if ((((uintptr_t)d | (uintptr_t)s) & 7u) == 0) {
        uint64_t *d64 = (uint64_t *)d;
        const uint64_t *s64 = (const uint64_t *)s;
        while (n >= 8) {
            *d64++ = *s64++;
            n -= 8;
        }
        d = (uint8_t *)d64;
        s = (const uint8_t *)s64;
    }
    while (n--)
        *d++ = *s++;
    return dst;
}

void *memmove(void *dst, const void *src, size_t n)
{
    uint8_t *d = (uint8_t *)dst;
    const uint8_t *s = (const uint8_t *)src;

    if (d == s || n == 0)
        return dst;
    if (d < s)
        return memcpy(dst, src, n);

    d += n;
    s += n;
    while (n--)
        *--d = *--s;
    return dst;
}

void *memset(void *dst, int c, size_t n)
{
    uint8_t *d = (uint8_t *)dst;
    uint8_t v = (uint8_t)c;

    if ((((uintptr_t)d) & 7u) == 0 && n >= 8) {
        uint64_t v64 = v;
        v64 |= v64 << 8;
        v64 |= v64 << 16;
        v64 |= v64 << 32;
        uint64_t *d64 = (uint64_t *)d;
        while (n >= 8) {
            *d64++ = v64;
            n -= 8;
        }
        d = (uint8_t *)d64;
    }
    while (n--)
        *d++ = v;
    return dst;
}

int memcmp(const void *a, const void *b, size_t n)
{
    const uint8_t *pa = (const uint8_t *)a;
    const uint8_t *pb = (const uint8_t *)b;

    while (n--) {
        if (*pa != *pb)
            return (int)*pa - (int)*pb;
        pa++;
        pb++;
    }
    return 0;
}
#endif /* !ZBOOT_HOST_TEST */

/* ---- Entry point called from head.S ---- */

int zboot_decompress(void *dst, size_t dst_cap,
                     const void *src, size_t src_len,
                     void *heap, size_t heap_size)
{
    heap_init(heap, heap_size);

#ifdef ZBOOT_ALGO_XZ
    xz_crc32_init();
    struct xz_dec *dec = xz_dec_init(XZ_SINGLE, 0);
    if (!dec)
        return -1;

    struct xz_buf buf;
    buf.in = (const uint8_t *)src;
    buf.in_pos = 0;
    buf.in_size = src_len;
    buf.out = (uint8_t *)dst;
    buf.out_pos = 0;
    buf.out_size = dst_cap;

    enum xz_ret ret = xz_dec_run(dec, &buf);
    xz_dec_end(dec);
    if (ret != XZ_STREAM_END || buf.out_pos != dst_cap)
        return -2;
#elif defined(ZBOOT_ALGO_ZSTD)
    size_t out_len = ZSTD_decompress(dst, dst_cap, src, src_len);
    if (ZSTD_isError(out_len) || out_len != dst_cap)
        return -2;
#endif

    /* Sanity-check decompressed ARM64 Linux kernel Image magic ("ARM\x64" @ 0x38) */
    const uint8_t *hdr = (const uint8_t *)dst;
    if (dst_cap < 64 ||
        hdr[0x38] != 'A' || hdr[0x39] != 'R' ||
        hdr[0x3a] != 'M' || hdr[0x3b] != 0x64)
        return -3;

    return 0;
}
