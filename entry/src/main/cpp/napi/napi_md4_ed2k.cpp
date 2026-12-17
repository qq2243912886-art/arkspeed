// ArkSpeed NAPI - calcEd2kHashBlock / calcEd2kHashFinal 绑定
#include "napi/native_api.h"

#include "../core/ed2k_hash.h"
#include "../core/md4.h"
#include "napi_registry.h"

namespace ark {

static napi_value CalcEd2kHashBlock(napi_env env, napi_callback_info info) {
    const uint8_t* data = nullptr;
    size_t len = 0;
    if (!GetArgData(env, info, &data, &len)) {
        return MakeErrResult(env, 1001, "argument must be ArrayBuffer or Uint8Array");
    }
    if (len > ED2K_CHUNK_SIZE) {
        return MakeErrResult(env, 1001, "block exceeds 9728000 bytes; split in ArkTS streaming reader");
    }
    return MakeOkResult(env, MakeString(env, md4_hex(data, len)));
}

static napi_value CalcEd2kHashFinal(napi_env env, napi_callback_info info) {
    std::vector<std::string> blockHashes;
    if (!GetArgStringArray(env, info, blockHashes)) {
        return MakeErrResult(env, 1001, "argument must be string[] of block hashes");
    }
    // totalSize 未知场景：由调用方按 aMule 特例规则追加空块哈希；
    // 此处按传入块数推导：0 块 → 空文件；1 块 → 块哈希本身；≥2 块 → 合并。
    uint64_t derivedSize = 0;
    if (blockHashes.size() == 1) {
        derivedSize = ED2K_CHUNK_SIZE; // 非整除单块语义（追加空块由 ArkTS 侧显式处理）
    } else if (blockHashes.size() > 1) {
        derivedSize = ED2K_CHUNK_SIZE * (blockHashes.size() - 1) + 1; // 强制非整除，按纯合并
    }
    std::string finalHex = ed2k_final_hash(blockHashes, derivedSize);
    if (finalHex.empty() && !blockHashes.empty()) {
        return MakeErrResult(env, 1001, "invalid block hash (must be 32 hex chars)");
    }
    return MakeOkResult(env, MakeString(env, finalHex));
}

size_t AppendMd4Ed2kExports(napi_property_descriptor* desc, size_t used) {
    desc[used++] = {"calcEd2kHashBlock", nullptr, CalcEd2kHashBlock, nullptr, nullptr, nullptr,
                    static_cast<napi_property_attributes>(napi_default), nullptr};
    desc[used++] = {"calcEd2kHashFinal", nullptr, CalcEd2kHashFinal, nullptr, nullptr, nullptr,
                    static_cast<napi_property_attributes>(napi_default), nullptr};
    return used;
}

} // namespace ark