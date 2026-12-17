// ArkSpeed NAPI - 模块注册 + 通用工具 + nativeVersion 接口
// 注册方式遵循官方惯例：napi_module 结构 + __attribute__((constructor))
#include "napi/native_api.h"

#include <cstring>
#include <string>
#include <vector>

#include "napi/napi_registry.h"

namespace ark {

// —— 通用工具实现 ——

bool GetArgData(napi_env env, napi_callback_info info, const uint8_t** data, size_t* len) {
    size_t argc = 1;
    napi_value argv[1];
    if (napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr) != napi_ok || argc < 1) {
        return false;
    }
    void* raw = nullptr;
    size_t dataLen = 0;
    bool ok = false;
    // 尝试 ArrayBuffer
    if (napi_get_arraybuffer_info(env, argv[0], &raw, &dataLen) == napi_ok) {
        ok = true;
    } else {
        // 尝试 TypedArray（Uint8Array）
        napi_typedarray_type type;
        size_t byteOffset = 0;
        size_t arrayLen = 0;
        void* abRaw = nullptr;
        napi_value ab;
        if (napi_get_typedarray_info(env, argv[0], &type, &arrayLen, &abRaw, &ab, &byteOffset) == napi_ok &&
            type == napi_uint8_array) {
            size_t abLen = 0;
            if (napi_get_arraybuffer_info(env, ab, &raw, &abLen) == napi_ok && abRaw != nullptr) {
                dataLen = arrayLen;
                raw = abRaw;
                ok = true;
            }
        }
    }
    if (!ok) {
        return false;
    }
    *data = static_cast<const uint8_t*>(raw);
    *len = dataLen;
    return true;
}

bool GetArgString(napi_env env, napi_callback_info info, std::string& out) {
    size_t argc = 1;
    napi_value argv[1];
    if (napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr) != napi_ok || argc < 1) {
        return false;
    }
    size_t strLen = 0;
    if (napi_get_value_string_utf8(env, argv[0], nullptr, 0, &strLen) != napi_ok) {
        return false;
    }
    out.resize(strLen);
    if (napi_get_value_string_utf8(env, argv[0], out.data(), strLen + 1, &strLen) != napi_ok) {
        return false;
    }
    out.resize(strLen);
    return true;
}

bool GetArgStringArray(napi_env env, napi_callback_info info, std::vector<std::string>& out) {
    size_t argc = 1;
    napi_value argv[1];
    if (napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr) != napi_ok || argc < 1) {
        return false;
    }
    bool isArray = false;
    if (napi_is_array(env, argv[0], &isArray) != napi_ok || !isArray) {
        return false;
    }
    uint32_t count = 0;
    if (napi_get_array_length(env, argv[0], &count) != napi_ok) {
        return false;
    }
    out.clear();
    out.reserve(count);
    for (uint32_t i = 0; i < count; ++i) {
        napi_value item;
        if (napi_get_element(env, argv[0], i, &item) != napi_ok) {
            return false;
        }
        size_t strLen = 0;
        if (napi_get_value_string_utf8(env, item, nullptr, 0, &strLen) != napi_ok) {
            return false;
        }
        std::string s(strLen, '\0');
        if (napi_get_value_string_utf8(env, item, s.data(), strLen + 1, &strLen) != napi_ok) {
            return false;
        }
        s.resize(strLen);
        out.push_back(std::move(s));
    }
    return true;
}

napi_value MakeOkResult(napi_env env, napi_value value) {
    napi_value result;
    napi_value okVal;
    napi_create_object(env, &result);
    napi_get_boolean(env, true, &okVal);
    napi_set_named_property(env, result, "ok", okVal);
    napi_set_named_property(env, result, "value", value);
    return result;
}

napi_value MakeErrResult(napi_env env, int code, const std::string& message) {
    napi_value result;
    napi_value okVal;
    napi_value codeVal;
    napi_create_object(env, &result);
    napi_get_boolean(env, false, &okVal);
    napi_create_int32(env, code, &codeVal);
    napi_set_named_property(env, result, "ok", okVal);
    napi_set_named_property(env, result, "code", codeVal);
    napi_set_named_property(env, result, "message", MakeString(env, message));
    return result;
}

void ThrowNativeError(napi_env env, int code, const std::string& message) {
    napi_value err;
    napi_value msg;
    std::string full = "ArkSpeedNativeError: code=" + std::to_string(code) + " " + message;
    napi_create_string_utf8(env, full.c_str(), full.size(), &msg);
    napi_create_error(env, nullptr, msg, &err);
    napi_throw(env, err);
}

napi_value MakeString(napi_env env, const std::string& s) {
    napi_value out;
    napi_create_string_utf8(env, s.c_str(), s.size(), &out);
    return out;
}

napi_value MakeArrayBuffer(napi_env env, const void* data, size_t len) {
    void* out = nullptr;
    napi_value ab;
    if (napi_create_arraybuffer(env, len, &out, &ab) != napi_ok) {
        return nullptr;
    }
    if (len > 0 && data != nullptr) {
        std::memcpy(out, data, len);
    }
    return ab;
}

napi_value MakeUint8Array(napi_env env, const void* data, size_t len) {
    void* out = nullptr;
    napi_value ab;
    if (napi_create_arraybuffer(env, len, &out, &ab) != napi_ok) {
        return nullptr;
    }
    if (len > 0 && data != nullptr) {
        std::memcpy(out, data, len);
    }
    napi_value typed;
    if (napi_create_typedarray(env, napi_uint8_array, len, ab, 0, &typed) != napi_ok) {
        return nullptr;
    }
    return typed;
}

// —— nativeVersion 接口 ——

static napi_value NativeVersion(napi_env env, napi_callback_info info) {
    return MakeString(env, "arktspeed-core 1.0.0");
}

// —— 模块注册 ——

napi_value Init(napi_env env, napi_value exports) {
    napi_property_descriptor desc[NAPI_MAX_EXPORTS];
    size_t used = 0;

    desc[used++] = {"nativeVersion", nullptr, NativeVersion, nullptr, nullptr, nullptr,
                    static_cast<napi_property_attributes>(napi_default), nullptr};
    used = AppendUrlParseExports(desc, used);
    used = AppendSha1Exports(desc, used);
    used = AppendMd4Ed2kExports(desc, used);
    used = AppendBencodeExports(desc, used);
    used = AppendTorrentExports(desc, used);
    used = AppendTrackerExports(desc, used);
    used = AppendPeerWireExports(desc, used);

    napi_define_properties(env, exports, used, desc);
    return exports;
}

static napi_module arktspeedModule = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = nullptr,
    .nm_register_func = Init,
    .nm_modname = "arktspeed",
    .nm_priv = nullptr,
    .reserved = {0},
};

} // namespace ark

extern "C" __attribute__((constructor)) void RegisterArktspeedModule(void) {
    napi_module_register(&ark::arktspeedModule);
}