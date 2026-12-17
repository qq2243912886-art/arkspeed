// ArkSpeed 原生内核 - MD4 纯函数实现（RFC 1320）
// 用途：eD2k 分块哈希（FR-1303 / FR-1006）
#ifndef ARKSPEED_CORE_MD4_H
#define ARKSPEED_CORE_MD4_H

#include <cstdint>
#include <cstddef>
#include <string>

namespace ark {

struct Md4Ctx {
    uint32_t h[4];
    uint64_t totalLen;
    uint8_t buf[64];
    size_t bufLen;
};

void md4_init(Md4Ctx& ctx);
void md4_update(Md4Ctx& ctx, const uint8_t* data, size_t len);
void md4_final(Md4Ctx& ctx, uint8_t out[16]);

// 一次性摘要，返回 32 位小写 hex
std::string md4_hex(const uint8_t* data, size_t len);

} // namespace ark

#endif // ARKSPEED_CORE_MD4_H