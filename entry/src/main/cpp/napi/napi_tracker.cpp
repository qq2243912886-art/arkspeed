// ArkSpeed NAPI - parseTrackerResponse 绑定
#include "napi/native_api.h"

#include "../core/tracker_resp.h"
#include "napi_registry.h"

namespace ark {

// 接口规约（设计 §3.2 #10）：输入为 tracker 响应中 peers 字段的原始字节（compact）。
// 同时兼容传入完整 bencode 响应：自动检测（首字节 i/d/l）。
static napi_value ParseTrackerResponse(napi_env env, napi_callback_info info) {
    const uint8_t* data = nullptr;
    size_t len = 0;
    if (!GetArgData(env, info, &data, &len)) {
        return MakeErrResult(env, 1001, "argument must be ArrayBuffer or Uint8Array");
    }

    std::vector<TrackerPeerEndpoint> peers;
    int rc;
    bool isBencodeRoot = len > 0 && (data[0] == 'd' || data[0] == 'i' || data[0] == 'l');
    int64_t interval = 0;
    std::string failureReason;
    if (isBencodeRoot) {
        TrackerParsed parsed = ark_parse_tracker_response(data, len);
        rc = parsed.errorCode;
        peers = std::move(parsed.peers);
        interval = parsed.interval;
        failureReason = parsed.failureReason;
        if (rc == TR_ERR_NOT_FOUND) {
            return MakeErrResult(env, 2005, "required field missing (peers)");
        }
        if (!failureReason.empty()) {
            return MakeErrResult(env, 2001, ("tracker failure reason: " + failureReason).c_str());
        }
    } else {
        rc = ark_parse_compact_peers(data, len, peers);
    }
    if (rc == TR_ERR_LENGTH_LIMIT) {
        return MakeErrResult(env, 2004, "peers field length is not a multiple of 6 or 18");
    }
    if (rc != TR_OK) {
        return MakeErrResult(env, rc, "invalid tracker response");
    }

    napi_value arr;
    napi_create_array(env, &arr);
    for (size_t i = 0; i < peers.size(); ++i) {
        napi_value ep;
        napi_create_object(env, &ep);
        napi_set_named_property(env, ep, "ip", MakeString(env, peers[i].ip));
        napi_value port;
        napi_create_int32(env, peers[i].port, &port);
        napi_set_named_property(env, ep, "port", port);
        napi_set_element(env, arr, static_cast<uint32_t>(i), ep);
    }
    return MakeOkResult(env, arr);
}

size_t AppendTrackerExports(napi_property_descriptor* desc, size_t used) {
    desc[used++] = {"parseTrackerResponse", nullptr, ParseTrackerResponse, nullptr, nullptr, nullptr,
                    static_cast<napi_property_attributes>(napi_default), nullptr};
    return used;
}

} // namespace ark