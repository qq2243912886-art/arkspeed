// ArkSpeed NAPI - parseBencode / encodeBencode 绑定
#include "napi/native_api.h"

#include <cmath>

#include "../core/bencode.h"
#include "napi_registry.h"

namespace ark {

namespace {

// BNode → napi_value（string/number/array/object）
napi_value NodeToNapi(napi_env env, const BNode& node) {
    switch (node.type) {
        case BNode::STR:
            return MakeString(env, node.str);
        case BNode::INT: {
            napi_value out;
            if (node.i > 9007199254740992LL || node.i < -9007199254740992LL) {
                // 超出 2^53 安全整数：返回 -1（调用方以 result 失败分支表达）
                napi_create_int32(env, -1, &out);
            } else {
                napi_create_int64(env, node.i, &out);
            }
            return out;
        }
        case BNode::LIST: {
            napi_value arr;
            napi_create_array(env, &arr);
            for (size_t i = 0; i < node.list.size(); ++i) {
                napi_set_element(env, arr, static_cast<uint32_t>(i), NodeToNapi(env, node.list[i]));
            }
            return arr;
        }
        case BNode::DICT: {
            napi_value obj;
            napi_create_object(env, &obj);
            for (const auto& kv : node.dict) {
                napi_set_named_property(env, obj, kv.first.c_str(), NodeToNapi(env, kv.second));
            }
            return obj;
        }
        default: {
            napi_value undefined;
            napi_get_undefined(env, &undefined);
            return undefined;
        }
    }
}

// napi_value → BNode（编码方向）
bool NapiToNode(napi_env env, napi_value v, BNode& out, int depth) {
    if (depth > 32) {
        return false;
    }
    napi_valuetype t;
    if (napi_typeof(env, v, &t) != napi_ok) {
        return false;
    }
    if (t == napi_string) {
        size_t strLen = 0;
        if (napi_get_value_string_utf8(env, v, nullptr, 0, &strLen) != napi_ok) {
            return false;
        }
        std::string s(strLen, '\0');
        if (napi_get_value_string_utf8(env, v, s.data(), strLen + 1, &strLen) != napi_ok) {
            return false;
        }
        s.resize(strLen);
        out = bstr(s);
        return true;
    }
    if (t == napi_number) {
        double d = 0;
        if (napi_get_value_double(env, v, &d) != napi_ok) {
            return false;
        }
        out = bint(static_cast<int64_t>(d));
        return true;
    }
    if (t == napi_object) {
        bool isArray = false;
        if (napi_is_array(env, v, &isArray) != napi_ok) {
            return false;
        }
        if (isArray) {
            out = blist();
            uint32_t count = 0;
            if (napi_get_array_length(env, v, &count) != napi_ok) {
                return false;
            }
            for (uint32_t i = 0; i < count; ++i) {
                napi_value item;
                if (napi_get_element(env, v, i, &item) != napi_ok) {
                    return false;
                }
                BNode child;
                if (!NapiToNode(env, item, child, depth + 1)) {
                    return false;
                }
                out.list.push_back(std::move(child));
            }
            return true;
        }
        // 普通对象 → 字典
        out = bdict();
        napi_value keys;
        if (napi_get_property_names(env, v, &keys) != napi_ok) {
            return false;
        }
        uint32_t count = 0;
        if (napi_get_array_length(env, keys, &count) != napi_ok) {
            return false;
        }
        for (uint32_t i = 0; i < count; ++i) {
            napi_value keyVal;
            if (napi_get_element(env, keys, i, &keyVal) != napi_ok) {
                return false;
            }
            size_t keyLen = 0;
            if (napi_get_value_string_utf8(env, keyVal, nullptr, 0, &keyLen) != napi_ok) {
                return false;
            }
            std::string key(keyLen, '\0');
            if (napi_get_value_string_utf8(env, keyVal, key.data(), keyLen + 1, &keyLen) != napi_ok) {
                return false;
            }
            key.resize(keyLen);
            napi_value prop;
            if (napi_get_property(env, v, keyVal, &prop) != napi_ok) {
                return false;
            }
            BNode child;
            if (!NapiToNode(env, prop, child, depth + 1)) {
                return false;
            }
            out.dict.emplace_back(key, std::move(child));
        }
        return true;
    }
    return false; // boolean/undefined/null/BigInt 不支持编码
}

} // namespace

static napi_value ParseBencode(napi_env env, napi_callback_info info) {
    const uint8_t* data = nullptr;
    size_t len = 0;
    if (!GetArgData(env, info, &data, &len)) {
        return MakeErrResult(env, 1001, "argument must be ArrayBuffer or Uint8Array");
    }
    BNode root;
    size_t consumed = 0;
    int rc = bencode_parse(data, len, root, consumed);
    if (rc == BE_ERR_TRUNCATED) {
        return MakeErrResult(env, 2002, "bencode data truncated");
    }
    if (rc != BE_OK) {
        return MakeErrResult(env, 2001, "invalid bencode structure");
    }
    return MakeOkResult(env, NodeToNapi(env, root));
}

static napi_value EncodeBencode(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1];
    if (napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr) != napi_ok || argc < 1) {
        ThrowNativeError(env, 1001, "encodeBencode requires one argument");
        return nullptr;
    }
    BNode root;
    if (!NapiToNode(env, argv[0], root, 0)) {
        ThrowNativeError(env, 1001, "value not encodable (string/number/array/plain object only)");
        return nullptr;
    }
    std::string encoded = bencode_encode(root);
    if (encoded.empty() && root.type != BNode::STR) {
        ThrowNativeError(env, 9001, "bencode encoding failed");
        return nullptr;
    }
    return MakeUint8Array(env, encoded.data(), encoded.size());
}

size_t AppendBencodeExports(napi_property_descriptor* desc, size_t used) {
    desc[used++] = {"parseBencode", nullptr, ParseBencode, nullptr, nullptr, nullptr,
                    static_cast<napi_property_attributes>(napi_default), nullptr};
    desc[used++] = {"encodeBencode", nullptr, EncodeBencode, nullptr, nullptr, nullptr,
                    static_cast<napi_property_attributes>(napi_default), nullptr};
    return used;
}

} // namespace ark