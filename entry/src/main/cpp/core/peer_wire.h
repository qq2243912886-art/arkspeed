// ArkSpeed 原生内核 - BitTorrent peer wire 协议编解码（BEP-3 / BEP-6 纯函数部分）
#ifndef ARKSPEED_CORE_PEER_WIRE_H
#define ARKSPEED_CORE_PEER_WIRE_H

#include <cstdint>
#include <cstddef>
#include <string>
#include <vector>

namespace ark {

constexpr int PW_OK = 0;
constexpr int PW_ERR_FORMAT = 2001;
constexpr int PW_ERR_TRUNCATED = 2002;
constexpr int PW_ERR_NEED_MORE = 2003;
constexpr int PW_ERR_LENGTH_LIMIT = 2004; // 消息长度前缀 > 128 KiB

constexpr size_t PW_HANDSHAKE_LEN = 68;
constexpr size_t PW_MAX_MESSAGE_LEN = 128 * 1024; // 128 KiB（握手消息除外）

// peer wire 消息 id（keepalive 为 -1）
constexpr int PW_MSG_KEEPALIVE = -1;
constexpr int PW_MSG_CHOKE = 0;
constexpr int PW_MSG_UNCHOKE = 1;
constexpr int PW_MSG_INTERESTED = 2;
constexpr int PW_MSG_NOT_INTERESTED = 3;
constexpr int PW_MSG_HAVE = 4;
constexpr int PW_MSG_BITFIELD = 5;

constexpr int PW_MSG_REQUEST = 6;
constexpr int PW_MSG_PIECE = 7;
constexpr int PW_MSG_CANCEL = 8;

struct PwHandshake {
    std::string infoHashHex;   // 40 位小写 hex
    std::string peerId;        // 20 字节（UTF-8 安全转码）
    uint8_t extensions[8];     // 保留字段
    int errorCode = PW_OK;
};

struct PwMessage {
    int kind = PW_MSG_KEEPALIVE; // -1 keepalive；0..8 见常量
    uint32_t pieceIndex = 0;
    uint32_t begin = 0;
    uint32_t length = 0;         // request/cancel 的请求长度
    std::vector<uint8_t> payload; // bitfield / piece.block 原始字节
    size_t totalLen = 0;         // 含 4 字节长度前缀的完整消息长度
};

// 构造 68 字节握手。infoHashHex 40 位 hex（大小写均可）；peerId 任意（不足 20 字节零填充，超长截断）。
// 非法 infoHashHex 返回空串。
std::string pw_build_handshake(const std::string& infoHashHex, const std::string& peerId);

// 解析 68 字节握手；数据不足 68 字节返回 PW_ERR_NEED_MORE；协议串不符返回 PW_ERR_FORMAT。
int pw_parse_handshake(const uint8_t* data, size_t len, PwHandshake& out);

// 编码无 payload 的定长消息（choke/unchoke/interested/not_interested）
std::string pw_build_simple(int kind);
// 编码 have
std::string pw_build_have(uint32_t pieceIndex);
// 编码 bitfield
std::string pw_build_bitfield(const uint8_t* bits, size_t len);
// 编码 request/cancel
std::string pw_build_request(int kind, uint32_t pieceIndex, uint32_t begin, uint32_t length);
// 编码 piece（block 数据）
std::string pw_build_piece(uint32_t pieceIndex, uint32_t begin, const uint8_t* block, size_t blockLen);
// 编码 keepalive
std::string pw_build_keepalive();

// 流式解析消息序列。尾部不完整消息不报错：consumed 记录完整消费量、needMore=true。
// 长度前缀 > 128 KiB（非握手上下文）返回 PW_ERR_LENGTH_LIMIT。
int pw_parse_messages(const uint8_t* data, size_t len,
                      std::vector<PwMessage>& out, size_t& consumed, bool& needMore);

} // namespace ark

#endif // ARKSPEED_CORE_PEER_WIRE_H