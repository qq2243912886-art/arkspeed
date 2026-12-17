// ArkSpeed 原生内核 - tracker announce 响应解析（compact peers，BEP-23）
#ifndef ARKSPEED_CORE_TRACKER_RESP_H
#define ARKSPEED_CORE_TRACKER_RESP_H

#include <cstdint>
#include <cstddef>
#include <string>
#include <vector>

#include "bencode.h"

namespace ark {

constexpr int TR_OK = 0;
constexpr int TR_ERR_FORMAT = 2001;
constexpr int TR_ERR_TRUNCATED = 2002;
constexpr int TR_ERR_LENGTH_LIMIT = 2004; // peers 字段长度非 6/18 倍数
constexpr int TR_ERR_NOT_FOUND = 2005;    // 缺 peers 字段

struct TrackerPeerEndpoint {
    std::string ip; // 点分 IPv4 或冒号分组 IPv6 文本
    uint16_t port = 0;
};

struct TrackerParsed {
    int errorCode = TR_OK;
    int64_t interval = 0;                 // announce interval（秒），缺失为 0
    std::string failureReason;            // failure reason 字段（有则非空）
    std::vector<TrackerPeerEndpoint> peers;
};

// 解析 tracker 响应 bencode 字节流：
// 提取 interval / failure reason；peers 若为二进制字符串按 BEP-23 compact 解析
// （6 字节 = 4B IPv4 + 2B 端口；18 字节 = 16B IPv6 + 2B 端口）。
TrackerParsed ark_parse_tracker_response(const uint8_t* data, size_t len);

// 仅解析 compact peers 字段（对应 NAPI parseTrackerResponse 直入模式）
int ark_parse_compact_peers(const uint8_t* data, size_t len, std::vector<TrackerPeerEndpoint>& out);

} // namespace ark

#endif // ARKSPEED_CORE_TRACKER_RESP_H