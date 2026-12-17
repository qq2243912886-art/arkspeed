// ArkSpeed 原生内核 - eD2k 哈希编排实现
#include "ed2k_hash.h"

#include "md4.h"

namespace ark {

std::string ed2k_normalize_block_hash(const std::string& hex) {
    if (hex.size() != 32) {
        return std::string();
    }
    for (char c : hex) {
        if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F'))) {
            return std::string();
        }
    }
    std::string out = hex;
    for (char& c : out) {
        if (c >= 'A' && c <= 'F') {
            c = static_cast<char>(c - 'A' + 'a');
        }
    }
    return out;
}

std::string ed2k_final_hash(const std::vector<std::string>& blockHashesHex, uint64_t totalSize) {
    // 空文件语义（FR-1303 规约第 5 条）
    if (totalSize == 0 || blockHashesHex.empty()) {
        return md4_hex(nullptr, 0);
    }

    std::vector<std::string> normalized;
    normalized.reserve(blockHashesHex.size());
    for (const std::string& h : blockHashesHex) {
        std::string n = ed2k_normalize_block_hash(h);
        if (n.empty()) {
            return std::string(); // 非法输入
        }
        normalized.push_back(n);
    }

    // aMule 兼容特例（R-06）：文件大小恰为块大小整数倍时追加空块哈希
    if (totalSize % ED2K_CHUNK_SIZE == 0) {
        normalized.push_back(md4_hex(nullptr, 0));
    }

    if (normalized.size() == 1) {
        return normalized[0];
    }

    // 多块：concat 所有块哈希（每块 16 字节二进制）后求 MD4
    std::vector<uint8_t> concat;
    concat.reserve(normalized.size() * 16);
    auto hexToBytes = [](const std::string& h, std::vector<uint8_t>& out) {
        auto hexVal = [](char c) -> int {
            if (c >= '0' && c <= '9') return c - '0';
            if (c >= 'a' && c <= 'f') return c - 'a' + 10;
            return -1;
        };
        for (size_t i = 0; i + 1 < h.size(); i += 2) {
            out.push_back(static_cast<uint8_t>(hexVal(h[i]) * 16 + hexVal(h[i + 1])));
        }
    };
    for (const std::string& h : normalized) {
        hexToBytes(h, concat);
    }
    return md4_hex(concat.data(), concat.size());
}

} // namespace ark