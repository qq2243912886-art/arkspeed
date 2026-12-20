// ArkSpeed 原生内核 - .torrent 元数据提取 + info_hash 计算（BEP-3）
#ifndef ARKSPEED_CORE_TORRENT_META_H
#define ARKSPEED_CORE_TORRENT_META_H

#include <cstdint>
#include <string>
#include <vector>

#include "bencode.h"

namespace ark {

// 与 Index.d.ts NativeErrCode 对齐
constexpr int TM_OK = 0;
constexpr int TM_ERR_FORMAT = 2001;    // bencode 非法
constexpr int TM_ERR_TRUNCATED = 2002; // bencode 截断
constexpr int TM_ERR_NOT_FOUND = 2005; // 缺 info 字典 / pieces 字段
constexpr int TM_ERR_INTERNAL = 9001;  // info 原始字节区间非法等内部错误

struct TorrentFileEntry {
    std::vector<std::string> path; // info.files[].path 逐级目录
    uint64_t length = 0;
};

struct TorrentMeta {
    std::string infoHashHex;      // 40 位小写 hex
    std::string name;             // info.name
    uint64_t size = 0;            // 总字节
    uint64_t pieceLength = 0;
    uint64_t pieceCount = 0;
    std::vector<uint8_t> pieces;  // 原始 piece 哈希区（20 × pieceCount）
    std::vector<TorrentFileEntry> files; // 单文件种子为单元素
    std::vector<std::string> trackers;   // announce + announce-list 展平去重
    bool isPrivate = false;
    int errorCode = TM_OK;
};

// 解析 .torrent 原始字节。失败时 errorCode != TM_OK，不抛异常。
TorrentMeta ark_parse_torrent(const uint8_t* data, size_t len);

} // namespace ark

#endif // ARKSPEED_CORE_TORRENT_META_H