// ArkSpeed 原生内核 - eD2k 分块哈希编排（对齐 aMule/eMule 语义）
// 块大小 9728000 字节；FR-1303 / FR-1006 / R-06
#ifndef ARKSPEED_CORE_ED2K_HASH_H
#define ARKSPEED_CORE_ED2K_HASH_H

#include <cstdint>
#include <string>
#include <vector>

namespace ark {

constexpr uint64_t ED2K_CHUNK_SIZE = 9728000ULL;

// 计算 eD2k 终哈希。
// blockHashesHex：各 9728000 字节块的 MD4 hex（小写，32 位）。
// totalSize：文件总字节数（用于 aMule 整除空块特例，R-06）。
// 规则：
//   totalSize == 0            → MD4("") = 31d6cfe0...
//   单块（非整除场景）         → 直接返回该块哈希
//   多块                       → MD4(concat(块哈希们))
//   totalSize > 0 且整除 9728000 → 追加 MD4("")（空块）后按多块合并（aMule 兼容）
//   输入块哈希非法（长度 != 32）→ 返回空串（调用方报 E_INVALID_ARG）
std::string ed2k_final_hash(const std::vector<std::string>& blockHashesHex, uint64_t totalSize);

// 校验是否为合法的 32 位小写/大写 hex 块哈希；输出归一小写形式；非法返回空串。
std::string ed2k_normalize_block_hash(const std::string& hex);

} // namespace ark

#endif // ARKSPEED_CORE_ED2K_HASH_H