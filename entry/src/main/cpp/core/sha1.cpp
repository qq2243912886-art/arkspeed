// ArkSpeed 原生内核 - SHA-1 实现
#include "sha1.h"

#include <cstring>

namespace ark {

namespace {

inline uint32_t rol(uint32_t v, uint32_t n) {
    return (v << n) | (v >> (32 - n));
}

void processBlock(Sha1Ctx& ctx, const uint8_t* block) {
    uint32_t w[80];
    for (int i = 0; i < 16; ++i) {
        w[i] = (static_cast<uint32_t>(block[i * 4]) << 24) |
               (static_cast<uint32_t>(block[i * 4 + 1]) << 16) |
               (static_cast<uint32_t>(block[i * 4 + 2]) << 8) |
               static_cast<uint32_t>(block[i * 4 + 3]);
    }
    for (int i = 16; i < 80; ++i) {
        w[i] = rol(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1);
    }
    uint32_t a = ctx.h[0], b = ctx.h[1], c = ctx.h[2], d = ctx.h[3], e = ctx.h[4];
    for (int i = 0; i < 80; ++i) {
        uint32_t f, k;
        if (i < 20) {
            f = (b & c) | ((~b) & d);
            k = 0x5A827999u;
        } else if (i < 40) {
            f = b ^ c ^ d;
            k = 0x6ED9EBA1u;
        } else if (i < 60) {
            f = (b & c) | (b & d) | (c & d);
            k = 0x8F1BBCDCu;
        } else {
            f = b ^ c ^ d;
            k = 0xCA62C1D6u;
        }
        uint32_t tmp = rol(a, 5) + f + e + k + w[i];
        e = d;
        d = c;
        c = rol(b, 30);
        b = a;
        a = tmp;
    }
    ctx.h[0] += a;
    ctx.h[1] += b;
    ctx.h[2] += c;
    ctx.h[3] += d;
    ctx.h[4] += e;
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

void sha1_init(Sha1Ctx& ctx) {
    ctx.h[0] = 0x67452301u;
    ctx.h[1] = 0xEFCDAB89u;
    ctx.h[2] = 0x98BADCFEu;
    ctx.h[3] = 0x10325476u;
    ctx.h[4] = 0xC3D2E1F0u;
    ctx.totalLen = 0;
    ctx.bufLen = 0;
    std::memset(ctx.buf, 0, sizeof(ctx.buf));
}

void sha1_update(Sha1Ctx& ctx, const uint8_t* data, size_t len) {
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

void sha1_final(Sha1Ctx& ctx, uint8_t out[20]) {
    uint64_t bitLen = ctx.totalLen * 8ULL;
    uint8_t pad = 0x80;
    sha1_update(ctx, &pad, 1);
    uint8_t zero = 0;
    while (ctx.bufLen != 56) {
        sha1_update(ctx, &zero, 1);
    }
    uint8_t lenBytes[8];
    for (int i = 0; i < 8; ++i) {
        lenBytes[i] = static_cast<uint8_t>((bitLen >> (56 - i * 8)) & 0xFF);
    }
    // 直接追加长度（此时 bufLen==56），不重复计入 totalLen 语义
    std::memcpy(ctx.buf + 56, lenBytes, 8);
    processBlock(ctx, ctx.buf);
    ctx.bufLen = 0;
    for (int i = 0; i < 5; ++i) {
        out[i * 4] = static_cast<uint8_t>((ctx.h[i] >> 24) & 0xFF);
        out[i * 4 + 1] = static_cast<uint8_t>((ctx.h[i] >> 16) & 0xFF);
        out[i * 4 + 2] = static_cast<uint8_t>((ctx.h[i] >> 8) & 0xFF);
        out[i * 4 + 3] = static_cast<uint8_t>(ctx.h[i] & 0xFF);
    }
}

std::string sha1_hex(const uint8_t* data, size_t len) {
    uint8_t digest[20];
    Sha1Ctx ctx;
    sha1_init(ctx);
    sha1_update(ctx, data, len);
    sha1_final(ctx, digest);
    return toHex(digest, 20);
}

std::string sha1_hex2(const uint8_t* a, size_t aLen, const uint8_t* b, size_t bLen) {
    uint8_t digest[20];
    Sha1Ctx ctx;
    sha1_init(ctx);
    sha1_update(ctx, a, aLen);
    sha1_update(ctx, b, bLen);
    sha1_final(ctx, digest);
    return toHex(digest, 20);
}

} // namespace ark