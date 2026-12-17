// ArkSpeed 原生内核 - SHA-1 纯函数实现（FIPS 180-4）
// 用途：BT piece 校验（FR-0909/0913）、info_hash 计算（FR-0901）
#ifndef ARKSPEED_CORE_SHA1_H
#define ARKSPEED_CORE_SHA1_H

#include <cstdint>
#include <cstddef>
#include <string>

namespace ark {

struct Sha1Ctx {
    uint32_t h[5];
    uint64_t totalLen; // 已处理字节数
    uint8_t buf[64];
    size_t bufLen;
};

void sha1_init(Sha1Ctx& ctx);
void sha1_update(Sha1Ctx& ctx, const uint8_t* data, size_t len);
void sha1_final(Sha1Ctx& ctx, uint8_t out[20]);

// 一次性摘要，返回 40 位小写 hex
std::string sha1_hex(const uint8_t* data, size_t len);

// 对两个独立缓冲区拼接做一次性摘要（避免真实拼接拷贝）
std::string sha1_hex2(const uint8_t* a, size_t aLen, const uint8_t* b, size_t bLen);

} // namespace ark

#endif // ARKSPEED_CORE_SHA1_H