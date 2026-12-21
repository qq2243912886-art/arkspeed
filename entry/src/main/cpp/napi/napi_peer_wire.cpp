// ArkSpeed NAPI - buildHandshake / parsePeerHandshake / buildPeerMessage / parsePeerMessage 绑定
#include "napi/native_api.h"

#include <cstring>

#include "../core/peer_wire.h"
#include "napi_registry.h"

namespace ark {

namespace {

napi_value MakePeerWireMessage(napi_env env, const PwMessage& m) {
    napi_value obj;
    napi_create_object(env, &obj);
    const char* kindStr = "keepalive";
    switch (m.kind) {
        case PW_MSG_KEEPALIVE: kindStr = "keepalive"; break;
        case PW_MSG_CHOKE: kindStr = "choke"; break;
        case PW_MSG_UNCHOKE: kindStr = "unchoke"; break;
        case PW_MSG_INTERESTED: kindStr = "interested"; break;
        case PW_MSG_NOT_INTERESTED: kindStr = "not_interested"; break;
        case PW_MSG_HAVE: kindStr = "have"; break;
        case PW_MSG_BITFIELD: kindStr = "bitfield"; break;
        case PW_MSG_REQUEST: kindStr = "request"; break;
        case PW_MSG_PIECE: kindStr = "piece"; break;
        case PW_MSG_CANCEL: kindStr = "cancel"; break;
        default: kindStr = "extended"; break;
    }
    napi_set_named_property(env, obj, "kind", MakeString(env, kindStr));
    if (m.kind == PW_MSG_HAVE || m.kind == PW_MSG_REQUEST ||
        m.kind == PW_MSG_PIECE || m.kind == PW_MSG_CANCEL) {
        napi_value v;
        napi_create_int64(env, static_cast<int64_t>(m.pieceIndex), &v);
        napi_set_named_property(env, obj, "pieceIndex", v);
        napi_create_int64(env, static_cast<int64_t>(m.begin), &v);
        napi_set_named_property(env, obj, "begin", v);
    }
    if (m.kind == PW_MSG_BITFIELD) {
        napi_set_named_property(env, obj, "bitfield",
                                MakeUint8Array(env, m.payload.data(), m.payload.size()));
    }
    if (m.kind == PW_MSG_PIECE) {
        napi_set_named_property(env, obj, "block",
                                MakeUint8Array(env, m.payload.data(), m.payload.size()));
    }
    if (m.kind > PW_MSG_CANCEL) {
        // 扩展消息/未知消息：payload 回传给 ArkTS（首字节为 extended message id）
        napi_set_named_property(env, obj, "block",
                                MakeUint8Array(env, m.payload.data(), m.payload.size()));
    }
    if (m.kind == PW_MSG_REQUEST || m.kind == PW_MSG_CANCEL) {
        napi_value v;
        napi_create_int64(env, static_cast<int64_t>(m.length), &v);
        napi_set_named_property(env, obj, "length", v);
    }
    return obj;
}

bool GetNumberProp(napi_env env, napi_value obj, const char* name, uint32_t* out) {
    napi_value v;
    if (napi_get_named_property(env, obj, name, &v) != napi_ok) {
        return false;
    }
    double d = 0;
    if (napi_get_value_double(env, v, &d) != napi_ok) {
        return false;
    }
    *out = static_cast<uint32_t>(d);
    return true;
}

} // namespace

static napi_value BuildHandshake(napi_env env, napi_callback_info info) {
    size_t argc = 2;
    napi_value argv[2];
    if (napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr) != napi_ok || argc < 2) {
        ThrowNativeError(env, 1001, "buildHandshake(infoHashHex, peerId) requires 2 arguments");
        return nullptr;
    }
    auto readStr = [&](napi_value v, std::string& out) -> bool {
        size_t strLen = 0;
        if (napi_get_value_string_utf8(env, v, nullptr, 0, &strLen) != napi_ok) {
            return false;
        }
        out.resize(strLen);
        if (napi_get_value_string_utf8(env, v, out.data(), strLen + 1, &strLen) != napi_ok) {
            return false;
        }
        out.resize(strLen);
        return true;
    };
    std::string infoHashHex;
    std::string peerId;
    if (!readStr(argv[0], infoHashHex) || !readStr(argv[1], peerId)) {
        ThrowNativeError(env, 1001, "arguments must be strings");
        return nullptr;
    }
    std::string hs = pw_build_handshake(infoHashHex, peerId);
    if (hs.empty()) {
        ThrowNativeError(env, 1001, "infoHashHex must be 40 hex chars");
        return nullptr;
    }
    return MakeUint8Array(env, hs.data(), hs.size());
}

static napi_value ParsePeerHandshake(napi_env env, napi_callback_info info) {
    const uint8_t* data = nullptr;
    size_t len = 0;
    if (!GetArgData(env, info, &data, &len)) {
        return MakeErrResult(env, 1001, "argument must be ArrayBuffer or Uint8Array");
    }
    PwHandshake hs;
    int rc = pw_parse_handshake(data, len, hs);
    if (rc == PW_ERR_NEED_MORE) {
        return MakeErrResult(env, 2003, "handshake incomplete (need 68 bytes)");
    }
    if (rc == PW_ERR_FORMAT) {
        return MakeErrResult(env, 2001, "invalid handshake (bad protocol string)");
    }
    if (rc != PW_OK) {
        return MakeErrResult(env, rc, "handshake parse failed");
    }
    napi_value obj;
    napi_create_object(env, &obj);
    napi_set_named_property(env, obj, "infoHashHex", MakeString(env, hs.infoHashHex));
    napi_set_named_property(env, obj, "peerId", MakeString(env, hs.peerId));
    napi_set_named_property(env, obj, "extensions", MakeUint8Array(env, hs.extensions, 8));
    return MakeOkResult(env, obj);
}

static napi_value BuildPeerMessage(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value argv[1];
    if (napi_get_cb_info(env, info, &argc, argv, nullptr, nullptr) != napi_ok || argc < 1) {
        ThrowNativeError(env, 1001, "buildPeerMessage(msg) requires one argument");
        return nullptr;
    }
    napi_value msg = argv[0];
    char kindBuf[32] = {0};
    {
        napi_value kindVal;
        if (napi_get_named_property(env, msg, "kind", &kindVal) != napi_ok) {
            ThrowNativeError(env, 1001, "msg.kind is required");
            return nullptr;
        }
        size_t kindLen = 0;
        if (napi_get_value_string_utf8(env, kindVal, nullptr, 0, &kindLen) != napi_ok) {
            ThrowNativeError(env, 1001, "msg.kind must be a string");
            return nullptr;
        }
        if (kindLen >= sizeof(kindBuf)) {
            ThrowNativeError(env, 1001, "msg.kind invalid");
            return nullptr;
        }
        if (napi_get_value_string_utf8(env, kindVal, kindBuf, sizeof(kindBuf), &kindLen) != napi_ok) {
            ThrowNativeError(env, 1001, "msg.kind invalid");
            return nullptr;
        }
    }
    std::string kind = kindBuf;
    std::string out;
    if (kind == "keepalive") {
        out = pw_build_keepalive();
    } else if (kind == "choke") {
        out = pw_build_simple(PW_MSG_CHOKE);
    } else if (kind == "unchoke") {
        out = pw_build_simple(PW_MSG_UNCHOKE);
    } else if (kind == "interested") {
        out = pw_build_simple(PW_MSG_INTERESTED);
    } else if (kind == "not_interested") {
        out = pw_build_simple(PW_MSG_NOT_INTERESTED);
    } else if (kind == "have") {
        uint32_t pieceIndex = 0;
        if (!GetNumberProp(env, msg, "pieceIndex", &pieceIndex)) {
            ThrowNativeError(env, 1001, "have requires pieceIndex");
            return nullptr;
        }
        out = pw_build_have(pieceIndex);
    } else if (kind == "bitfield") {
        napi_value bf;
        bool isTA = false;
        if (napi_get_named_property(env, msg, "bitfield", &bf) != napi_ok ||
            (napi_is_typedarray(env, bf, &isTA) == napi_ok && !isTA)) {
            ThrowNativeError(env, 1001, "bitfield requires bitfield Uint8Array");
            return nullptr;
        }
        const uint8_t* data = nullptr;
        size_t len = 0;
        if (!GetArgData(env, info, &data, &len) || data == nullptr) {
            ThrowNativeError(env, 1001, "bitfield data invalid");
            return nullptr;
        }
        out = pw_build_bitfield(data, len);
    } else if (kind == "request" || kind == "cancel") {
        uint32_t pieceIndex = 0;
        uint32_t begin = 0;
        uint32_t length = 0;
        if (!GetNumberProp(env, msg, "pieceIndex", &pieceIndex) ||
            !GetNumberProp(env, msg, "begin", &begin) ||
            !GetNumberProp(env, msg, "length", &length)) {
            ThrowNativeError(env, 1001, (kind + " requires pieceIndex/begin/length").c_str());
            return nullptr;
        }
        out = pw_build_request(kind == "request" ? PW_MSG_REQUEST : PW_MSG_CANCEL,
                               pieceIndex, begin, length);
    } else if (kind == "piece") {
        uint32_t pieceIndex = 0;
        uint32_t begin = 0;
        if (!GetNumberProp(env, msg, "pieceIndex", &pieceIndex) ||
            !GetNumberProp(env, msg, "begin", &begin)) {
            ThrowNativeError(env, 1001, "piece requires pieceIndex/begin");
            return nullptr;
        }
        napi_value blockVal;
        if (napi_get_named_property(env, msg, "block", &blockVal) != napi_ok) {
            ThrowNativeError(env, 1001, "piece requires block Uint8Array");
            return nullptr;
        }
        // 从 block 属性提取数据
        void* raw = nullptr;
        size_t blockLen = 0;
        void* abRaw = nullptr;
        napi_value ab;
        size_t byteOffset = 0;
        size_t elemLen = 0;
        napi_typedarray_type t;
        if (napi_get_typedarray_info(env, blockVal, &t, &elemLen, &abRaw, &ab, &byteOffset) == napi_ok &&
            t == napi_uint8_array) {
            size_t abLen = 0;
            if (napi_get_arraybuffer_info(env, ab, &raw, &abLen) == napi_ok && abRaw != nullptr) {
                blockLen = elemLen;
            }
        } else if (napi_get_arraybuffer_info(env, blockVal, &raw, &blockLen) != napi_ok) {
            ThrowNativeError(env, 1001, "piece block data invalid");
            return nullptr;
        }
        out = pw_build_piece(pieceIndex, begin, static_cast<const uint8_t*>(raw), blockLen);
    } else {
        ThrowNativeError(env, 1001, "unknown msg.kind");
        return nullptr;
    }
    return MakeUint8Array(env, out.data(), out.size());
}

static napi_value ParsePeerMessage(napi_env env, napi_callback_info info) {
    const uint8_t* data = nullptr;
    size_t len = 0;
    if (!GetArgData(env, info, &data, &len)) {
        return MakeErrResult(env, 1001, "argument must be ArrayBuffer or Uint8Array");
    }
    std::vector<PwMessage> messages;
    size_t consumed = 0;
    bool needMore = false;
    int rc = pw_parse_messages(data, len, messages, consumed, needMore);
    if (rc == PW_ERR_LENGTH_LIMIT) {
        return MakeErrResult(env, 2004, "message length prefix exceeds 128 KiB");
    }
    if (rc != PW_OK) {
        return MakeErrResult(env, rc, "peer message parse failed");
    }
    napi_value result;
    napi_value arr;
    napi_create_array(env, &arr);
    for (size_t i = 0; i < messages.size(); ++i) {
        napi_set_element(env, arr, static_cast<uint32_t>(i), MakePeerWireMessage(env, messages[i]));
    }
    napi_value consumedVal;
    napi_value needMoreVal;
    napi_create_object(env, &result);
    napi_create_int64(env, static_cast<int64_t>(consumed), &consumedVal);
    napi_get_boolean(env, needMore, &needMoreVal);
    napi_set_named_property(env, result, "messages", arr);
    napi_set_named_property(env, result, "consumedBytes", consumedVal);
    napi_set_named_property(env, result, "needMore", needMoreVal);
    return MakeOkResult(env, result);
}

size_t AppendPeerWireExports(napi_property_descriptor* desc, size_t used) {
    desc[used++] = {"buildHandshake", nullptr, BuildHandshake, nullptr, nullptr, nullptr,
                    static_cast<napi_property_attributes>(napi_default), nullptr};
    desc[used++] = {"parsePeerHandshake", nullptr, ParsePeerHandshake, nullptr, nullptr, nullptr,
                    static_cast<napi_property_attributes>(napi_default), nullptr};
    desc[used++] = {"buildPeerMessage", nullptr, BuildPeerMessage, nullptr, nullptr, nullptr,
                    static_cast<napi_property_attributes>(napi_default), nullptr};
    desc[used++] = {"parsePeerMessage", nullptr, ParsePeerMessage, nullptr, nullptr, nullptr,
                    static_cast<napi_property_attributes>(napi_default), nullptr};
    return used;
}

} // namespace ark