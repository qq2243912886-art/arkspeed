// ArkSpeed 原生内核 - MD4 实现（RFC 1320）
#include "md4.h"

#include <cstring>

namespace ark {

namespace {

inline uint32_t rol(uint32_t v, uint32_t n) {
    return (v << n) | (v >> (32 - n));
}

inline uint32_t loadLe32(const uint8_t* p) {
    return static_cast<uint32_t>(p[0]) |
           (static_cast<uint32_t>(p[1]) << 8) |
           (static_cast<uint32_t>(p[2]) << 16) |
           (static_cast<uint32_t>(p[3]) << 24);
}

void processBlock(Md4Ctx& ctx, const uint8_t* block) {
    uint32_t x[16];
    for (int i = 0; i < 16; ++i) {
        x[i] = loadLe32(block + i * 4);
    }
    uint32_t a = ctx.h[0], b = ctx.h[1], c = ctx.h[2], d = ctx.h[3];

    // Round 1
    a = rol(a + (b & c | ~b & d) + x[0], 3);
    d = rol(d + (a & b | ~a & c) + x[1], 7);
    c = rol(c + (d & a | ~d & b) + x[2], 11);
    b = rol(b + (c & d | ~c & a) + x[3], 19);
    a = rol(a + (b & c | ~b & d) + x[4], 3);
    d = rol(d + (a & b | ~a & c) + x[5], 7);
    c = rol(c + (d & a | ~d & b) + x[6], 11);
    b = rol(b + (c & d | ~c & a) + x[7], 19);
    a = rol(a + (b & c | ~b & d) + x[8], 3);
    d = rol(d + (a & b | ~a & c) + x[9], 7);
    c = rol(c + (d & a | ~d & b) + x[10], 11);
    b = rol(b + (c & d | ~c & a) + x[11], 19);
    a = rol(a + (b & c | ~b & d) + x[12], 3);
    d = rol(d + (a & b | ~a & c) + x[13], 7);
    c = rol(c + (d & a | ~d & b) + x[14], 11);
    b = rol(b + (c & d | ~c & a) + x[15], 19);

    // Round 2
    a = rol(a + ((b & c) | (b & d) | (c & d)) + x[0] + 0x5A827999u, 3);
    d = rol(d + ((a & b) | (a & c) | (b & c)) + x[4] + 0x5A827999u, 5);
    c = rol(c + ((d & a) | (d & b) | (a & b)) + x[8] + 0x5A827999u, 9);
    b = rol(b + ((c & d) | (c & a) | (d & a)) + x[12] + 0x5A827999u, 13);
    a = rol(a + ((b & c) | (b & d) | (c & d)) + x[1] + 0x5A827999u, 3);
    d = rol(d + ((a & b) | (a & c) | (b & c)) + x[5] + 0x5A827999u, 5);
    c = rol(c + ((d & a) | (d & b) | (a & b)) + x[9] + 0x5A827999u, 9);
    b = rol(b + ((c & d) | (c & a) | (d & a)) + x[13] + 0x5A827999u, 13);
    a = rol(a + ((b & c) | (b & d) | (c & d)) + x[2] + 0x5A827999u, 3);
    d = rol(d + ((a & b) | (a & c) | (b & c)) + x[6] + 0x5A827999u, 5);
    c = rol(c + ((d & a) | (d & b) | (a & b)) + x[10] + 0x5A827999u, 9);
    b = rol(b + ((c & d) | (c & a) | (d & a)) + x[14] + 0x5A827999u, 13);
    a = rol(a + ((b & c) | (b & d) | (c & d)) + x[3] + 0x5A827999u, 3);
    d = rol(d + ((a & b) | (a & c) | (b & c)) + x[7] + 0x5A827999u, 5);
    c = rol(c + ((d & a) | (d & b) | (a & b)) + x[11] + 0x5A827999u, 9);
    b = rol(b + ((c & d) | (c & a) | (d & a)) + x[15] + 0x5A827999u, 13);

    // Round 3
    a = rol(a + (b ^ c ^ d) + x[0] + 0x6ED9EBA1u, 3);
    d = rol(d + (a ^ b ^ c) + x[8] + 0x6ED9EBA1u, 9);
    c = rol(c + (d ^ a ^ b) + x[4] + 0x6ED9EBA1u, 11);
    b = rol(b + (c ^ d ^ a) + x[12] + 0x6ED9EBA1u, 15);
    a = rol(a + (b ^ c ^ d) + x[2] + 0x6ED9EBA1u, 3);
    d = rol(d + (a ^ b ^ c) + x[10] + 0x6ED9EBA1u, 9);
    c = rol(c + (d ^ a ^ b) + x[6] + 0x6ED9EBA1u, 11);
    b = rol(b + (c ^ d ^ a) + x[14] + 0x6ED9EBA1u, 15);
    a = rol(a + (b ^ c ^ d) + x[1] + 0x6ED9EBA1u, 3);
    d = rol(d + (a ^ b ^ c) + x[9] + 0x6ED9EBA1u, 9);
    c = rol(c + (d ^ a ^ b) + x[5] + 0x6ED9EBA1u, 11);
    b = rol(b + (c ^ d ^ a) + x[13] + 0x6ED9EBA1u, 15);
    a = rol(a + (b ^ c ^ d) + x[3] + 0x6ED9EBA1u, 3);
    d = rol(d + (a ^ b ^ c) + x[11] + 0x6ED9EBA1u, 9);
    c = rol(c + (d ^ a ^ b) + x[7] + 0x6ED9EBA1u, 11);
    b = rol(b + (c ^ d ^ a) + x[15] + 0x6ED9EBA1u, 15);

    ctx.h[0] += a;
    ctx.h[1] += b;
    ctx.h[2] += c;
    ctx.h[3] += d;
}

std::string toHex(const uint8_t* digest, size_t len) {
    static const char* hexDigits = "0123456789abcdef";
    std::string out;
    out.reserve(len * 2);
    for (size_t i = 0; i < len; ++i) {
        out.push_back(hexDigits[digest[i] >> 4]);
        out.push_back(hexDigits[digest[i] & 0x0F]);
    }
    return out;
}

} // namespace

void md4_init(Md4Ctx& ctx) {
    ctx.h[0] = 0x67452301u;
    ctx.h[1] = 0xEFCDAB89u;
    ctx.h[2] = 0x98BADCFEu;
    ctx.h[3] = 0x10325476u;
    ctx.totalLen = 0;
    ctx.bufLen = 0;
    std::memset(ctx.buf, 0, sizeof(ctx.buf));
}

void md4_update(Md4Ctx& ctx, const uint8_t* data, size_t len) {
    ctx.totalLen += len;
    if (ctx.bufLen > 0) {
        size_t need = 64 - ctx.bufLen;
        size_t take = len < need ? len : need;
        std::memcpy(ctx.buf + ctx.bufLen, data, take);
        ctx.bufLen += take;
        data += take;
        len -= take;
        if (ctx.bufLen == 64) {
            processBlock(ctx, ctx.buf);
            ctx.bufLen = 0;
        }
    }
    while (len >= 64) {
        processBlock(ctx, data);
        data += 64;
        len -= 64;
    }
    if (len > 0) {
        std::memcpy(ctx.buf, data, len);
        ctx.bufLen = len;
    }
}

void md4_final(Md4Ctx& ctx, uint8_t out[16]) {
    uint64_t bitLen = ctx.totalLen * 8ULL;
    uint8_t pad = 0x80;
    md4_update(ctx, &pad, 1);
    uint8_t zero = 0;
    while (ctx.bufLen != 56) {
        md4_update(ctx, &zero, 1);
    }
    uint8_t lenBytes[8];
    for (int i = 0; i < 8; ++i) {
        lenBytes[i] = static_cast<uint8_t>((bitLen >> (i * 8)) & 0xFF);
    }
    std::memcpy(ctx.buf + 56, lenBytes, 8);
    processBlock(ctx, ctx.buf);
    ctx.bufLen = 0;
    for (int i = 0; i < 4; ++i) {
        out[i * 4] = static_cast<uint8_t>(ctx.h[i] & 0xFF);
        out[i * 4 + 1] = static_cast<uint8_t>((ctx.h[i] >> 8) & 0xFF);
        out[i * 4 + 2] = static_cast<uint8_t>((ctx.h[i] >> 16) & 0xFF);
        out[i * 4 + 3] = static_cast<uint8_t>((ctx.h[i] >> 24) & 0xFF);
    }
}

std::string md4_hex(const uint8_t* data, size_t len) {
    uint8_t digest[16];
    Md4Ctx ctx;
    md4_init(ctx);
    md4_update(ctx, data, len);
    md4_final(ctx, digest);
    return toHex(digest, 16);
}

} // namespace ark