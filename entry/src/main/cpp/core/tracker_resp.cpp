// ArkSpeed 原生内核 - tracker 响应解析实现
#include "tracker_resp.h"

#include <cstdio>

namespace ark {

namespace {

std::string ipv4Text(const uint8_t* p) {
    char buf[16];
    std::snprintf(buf, sizeof(buf), "%u.%u.%u.%u",
                  static_cast<unsigned>(p[0]), static_cast<unsigned>(p[1]),
                  static_cast<unsigned>(p[2]), static_cast<unsigned>(p[3]));
    return std::string(buf);
}

std::string ipv6Text(const uint8_t* p) {
    // 冒号分组十六进制（不做 :: 压缩，保持确定性输出）
    static const char* hexDigits = "0123456789abcdef";
    std::string out;
    for (int g = 0; g < 8; ++g) {
        if (g > 0) {
            out.push_back(':');
        }
        out.push_back(hexDigits[p[g * 2] >> 4]);
        out.push_back(hexDigits[p[g * 2] & 0x0F]);
        out.push_back(hexDigits[p[g * 2 + 1] >> 4]);
        out.push_back(hexDigits[p[g * 2 + 1] & 0x0F]);
    }
    return out;
}

} // namespace

int ark_parse_compact_peers(const uint8_t* data, size_t len,
                            std::vector<TrackerPeerEndpoint>& out) {
    if (len == 0) {
        return TR_OK; // 空 peers 视为无端点
    }
    if (len % 6 == 0) {
        for (size_t i = 0; i + 6 <= len; i += 6) {
            TrackerPeerEndpoint ep;
            ep.ip = ipv4Text(data + i);
            ep.port = static_cast<uint16_t>((data[i + 4] << 8) | data[i + 5]);
            out.push_back(std::move(ep));
        }
        return TR_OK;
    }
    if (len % 18 == 0) {
        for (size_t i = 0; i + 18 <= len; i += 18) {
            TrackerPeerEndpoint ep;
            ep.ip = ipv6Text(data + i);
            ep.port = static_cast<uint16_t>((data[i + 16] << 8) | data[i + 17]);
            out.push_back(std::move(ep));
        }
        return TR_OK;
    }
    return TR_ERR_LENGTH_LIMIT;
}

TrackerParsed ark_parse_tracker_response(const uint8_t* data, size_t len) {
    TrackerParsed out;
    BNode root;
    size_t consumed = 0;
    int rc = bencode_parse(data, len, root, consumed);
    if (rc == BE_ERR_TRUNCATED) {
        out.errorCode = TR_ERR_TRUNCATED;
        return out;
    }
    if (rc != BE_OK || root.type != BNode::DICT) {
        out.errorCode = TR_ERR_FORMAT;
        return out;
    }

    const BNode* reason = root.find("failure reason");
    if (reason != nullptr && reason->type == BNode::STR) {
        out.failureReason = reason->str;
    }
    const BNode* interval = root.find("interval");
    if (interval != nullptr && interval->type == BNode::INT) {
        out.interval = interval->i;
    }

    const BNode* peers = root.find("peers");
    if (peers == nullptr) {
        out.errorCode = TR_ERR_NOT_FOUND;
        return out;
    }
    if (peers->type == BNode::STR) {
        // compact 模式
        out.errorCode = ark_parse_compact_peers(
            reinterpret_cast<const uint8_t*>(peers->str.data()), peers->str.size(), out.peers);
        return out;
    }
    if (peers->type == BNode::LIST) {
        // dictionary 模式（BEP-3 官方格式）
        for (const BNode& p : peers->list) {
            if (p.type != BNode::DICT) {
                continue;
            }
            TrackerPeerEndpoint ep;
            const BNode* ip = p.find("ip");
            const BNode* port = p.find("port");
            if (ip != nullptr && ip->type == BNode::STR) {
                ep.ip = ip->str;
            }
            if (port != nullptr && port->type == BNode::INT && port->i >= 0 && port->i <= 65535) {
                ep.port = static_cast<uint16_t>(port->i);
            }
            if (!ep.ip.empty() && ep.port > 0) {
                out.peers.push_back(std::move(ep));
            }
        }
        out.errorCode = TR_OK;
        return out;
    }
    out.errorCode = TR_ERR_FORMAT;
    return out;
}

} // namespace ark