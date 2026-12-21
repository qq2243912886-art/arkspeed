// ArkSpeed 原生内核 - peer wire 编解码实现
#include "peer_wire.h"

#include "sha1.h"

#include <cstdio>

namespace ark {

namespace {

void appendU32(std::string& out, uint32_t v) {
    out.push_back(static_cast<char>((v >> 24) & 0xFF));
    out.push_back(static_cast<char>((v >> 16) & 0xFF));
    out.push_back(static_cast<char>((v >> 8) & 0xFF));
    out.push_back(static_cast<char>(v & 0xFF));
}

uint32_t readU32(const uint8_t* p) {
    return (static_cast<uint32_t>(p[0]) << 24) |
           (static_cast<uint32_t>(p[1]) << 16) |
           (static_cast<uint32_t>(p[2]) << 8) |
           static_cast<uint32_t>(p[3]);
}

} // namespace

std::string pw_build_handshake(const std::string& infoHashHex, const std::string& peerId) {
    if (infoHashHex.size() != 40) {
        return std::string();
    }
    uint8_t ih[20];
    auto hexVal = [](char c) -> int {
        if (c >= '0' && c <= '9') return c - '0';
        if (c >= 'a' && c <= 'f') return c - 'a' + 10;
        if (c >= 'A' && c <= 'F') return c - 'A' + 10;
        return -1;
    };
    for (size_t i = 0; i < 20; ++i) {
        int hi = hexVal(infoHashHex[i * 2]);
        int lo = hexVal(infoHashHex[i * 2 + 1]);
        if (hi < 0 || lo < 0) {
            return std::string();
        }
        ih[i] = static_cast<uint8_t>(hi * 16 + lo);
    }

    std::string out;
    out.reserve(PW_HANDSHAKE_LEN);
    out.push_back(static_cast<char>(0x13));
    out += "BitTorrent protocol"; // 19 字节
    for (int i = 0; i < 8; ++i) {
        // 保留字段第 5 字节 bit 0x10 表示支持 BEP-10 扩展协议
        out.push_back(static_cast<char>(i == 5 ? 0x10 : 0));
    }
    out.append(reinterpret_cast<const char*>(ih), 20);
    std::string pid = peerId;
    if (pid.size() < 20) {
        pid.append(20 - pid.size(), '\0');
    } else if (pid.size() > 20) {
        pid = pid.substr(0, 20);
    }
    out += pid;
    return out;
}

int pw_parse_handshake(const uint8_t* data, size_t len, PwHandshake& out) {
    if (len < PW_HANDSHAKE_LEN) {
        return PW_ERR_NEED_MORE;
    }
    if (data[0] != 0x13) {
        return PW_ERR_FORMAT;
    }
    const char* proto = reinterpret_cast<const char*>(data + 1);
    if (std::string(proto, 19) != "BitTorrent protocol") {
        return PW_ERR_FORMAT;
    }
    for (int i = 0; i < 8; ++i) {
        out.extensions[i] = data[20 + i];
    }
    static const char* hexDigits = "0123456789abcdef";
    out.infoHashHex.reserve(40);
    for (int i = 0; i < 20; ++i) {
        uint8_t b = data[28 + i];
        out.infoHashHex.push_back(hexDigits[b >> 4]);
        out.infoHashHex.push_back(hexDigits[b & 0x0F]);
    }
    // peerId：以 UTF-8 安全方式转码（非法字节替换为 '?'）
    out.peerId.clear();
    out.peerId.reserve(20);
    for (int i = 0; i < 20; ++i) {
        uint8_t b = data[48 + i];
        out.peerId.push_back(b >= 0x20 && b < 0x7F ? static_cast<char>(b) : '?');
    }
    return PW_OK;
}

std::string pw_build_keepalive() {
    return std::string(4, '\0');
}

std::string pw_build_simple(int kind) {
    std::string out;
    appendU32(out, 1);
    out.push_back(static_cast<char>(kind));
    return out;
}

std::string pw_build_have(uint32_t pieceIndex) {
    std::string out;
    appendU32(out, 5);
    out.push_back(static_cast<char>(PW_MSG_HAVE));
    appendU32(out, pieceIndex);
    return out;
}

std::string pw_build_bitfield(const uint8_t* bits, size_t len) {
    std::string out;
    appendU32(out, static_cast<uint32_t>(1 + len));
    out.push_back(static_cast<char>(PW_MSG_BITFIELD));
    if (bits != nullptr && len > 0) {
        out.append(reinterpret_cast<const char*>(bits), len);
    }
    return out;
}

std::string pw_build_request(int kind, uint32_t pieceIndex, uint32_t begin, uint32_t length) {
    std::string out;
    appendU32(out, 13);
    out.push_back(static_cast<char>(kind));
    appendU32(out, pieceIndex);
    appendU32(out, begin);
    appendU32(out, length);
    return out;
}

std::string pw_build_piece(uint32_t pieceIndex, uint32_t begin, const uint8_t* block, size_t blockLen) {
    std::string out;
    appendU32(out, static_cast<uint32_t>(9 + blockLen));
    out.push_back(static_cast<char>(PW_MSG_PIECE));
    appendU32(out, pieceIndex);
    appendU32(out, begin);
    if (block != nullptr && blockLen > 0) {
        out.append(reinterpret_cast<const char*>(block), blockLen);
    }
    return out;
}

int pw_parse_messages(const uint8_t* data, size_t len,
                      std::vector<PwMessage>& out, size_t& consumed, bool& needMore) {
    consumed = 0;
    needMore = false;
    size_t pos = 0;
    while (true) {
        if (len - pos < 4) {
            needMore = pos < len;
            return PW_OK;
        }
        uint32_t msgLen = readU32(data + pos);
        if (msgLen == 0) {
            // keepalive
            PwMessage m;
            m.kind = PW_MSG_KEEPALIVE;
            m.totalLen = 4;
            out.push_back(std::move(m));
            pos += 4;
            consumed = pos;
            continue;
        }
        if (msgLen > PW_MAX_MESSAGE_LEN) {
            return PW_ERR_LENGTH_LIMIT;
        }
        if (len - pos - 4 < msgLen) {
            needMore = true;
            return PW_OK;
        }
        const uint8_t* body = data + pos + 4;
        PwMessage m;
        m.kind = static_cast<int>(body[0]);
        m.totalLen = 4 + msgLen;
        switch (m.kind) {
            case PW_MSG_HAVE:
                if (msgLen != 5) {
                    return PW_ERR_FORMAT;
                }
                m.pieceIndex = readU32(body + 1);
                break;
            case PW_MSG_BITFIELD:
                m.payload.assign(body + 1, body + msgLen);
                break;
            case PW_MSG_REQUEST:
            case PW_MSG_CANCEL:
                if (msgLen != 13) {
                    return PW_ERR_FORMAT;
                }
                m.pieceIndex = readU32(body + 1);
                m.begin = readU32(body + 5);
                m.length = readU32(body + 9);
                break;
            case PW_MSG_PIECE:
                if (msgLen < 9) {
                    return PW_ERR_FORMAT;
                }
                m.pieceIndex = readU32(body + 1);
                m.begin = readU32(body + 5);
                m.payload.assign(body + 9, body + msgLen);
                break;
            case PW_MSG_CHOKE:
            case PW_MSG_UNCHOKE:
            case PW_MSG_INTERESTED:
            case PW_MSG_NOT_INTERESTED:
                if (msgLen != 1) {
                    return PW_ERR_FORMAT;
                }
                break;
            default:
                // 未知消息 id：按 DHT/扩展消息跳过（payload 原样保留）
                m.payload.assign(body + 1, body + msgLen);
                break;
        }
        out.push_back(std::move(m));
        pos += 4 + msgLen;
        consumed = pos;
    }
}

} // namespace ark