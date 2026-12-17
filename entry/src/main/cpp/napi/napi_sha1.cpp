// ArkSpeed NAPI - sha1Hex / md4Hex 绑定
#include "napi/native_api.h"

#include <cstring>

#include "../core/sha1.h"
#include "../core/md4.h"
#include "napi_registry.h"

namespace ark {

// 单次输入上限 16 MiB（设计规约 §3.4 第 3 条）
constexpr size_t DIGEST_MAX_INPUT = 16u * 1024u * 1024u;

static napi_value Sha1Hex(napi_env env, napi_callback_info info) {
    const uint8_t* data = nullptr;
    size_t len = 0;
    if (!GetArgData(env, info, &data, &len)) {
        return MakeErrResult(env, 1001, "argument must be ArrayBuffer or Uint8Array");
    }
    if (len > DIGEST_MAX_INPUT) {
        return MakeErrResult(env, 2004, "input exceeds 16 MiB limit");
    }
    return MakeOkResult(env, MakeString(env, sha1_hex(data, len)));
}

static napi_value Md4Hex(napi_env env, napi_callback_info info) {
    const uint8_t* data = nullptr;
    size_t len = 0;
    if (!GetArgData(env, info, &data, &len)) {
        return MakeErrResult(env, 1001, "argument must be ArrayBuffer or Uint8Array");
    }
    if (len > DIGEST_MAX_INPUT) {
        return MakeErrResult(env, 2004, "input exceeds 16 MiB limit");
    }
    return MakeOkResult(env, MakeString(env, md4_hex(data, len)));
}

size_t AppendSha1Exports(napi_property_descriptor* desc, size_t used) {
    desc[used++] = {"sha1Hex", nullptr, Sha1Hex, nullptr, nullptr, nullptr,
                    static_cast<napi_property_attributes>(napi_default), nullptr};
    desc[used++] = {"md4Hex", nullptr, Md4Hex, nullptr, nullptr, nullptr,
                    static_cast<napi_property_attributes>(napi_default), nullptr};
    return used;
}

} // namespace ark