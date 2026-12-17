// ArkSpeed 原生内核 - .torrent 元数据提取实现
#include "torrent_meta.h"

#include "sha1.h"

namespace ark {

namespace {

std::string hexBytes(const uint8_t* data, size_t len) {
    static const char* hexDigits = "0123456789abcdef";
    std::string out;
    out.reserve(len * 2);
    for (size_t i = 0; i < len; ++i) {
        out.push_back(hexDigits[data[i] >> 4]);
        out.push_back(hexDigits[data[i] & 0x0F]);
    }
    return out;
}

void collectTrackers(const BNode& root, TorrentMeta& meta) {
    const BNode* announce = root.find("announce");
    if (announce != nullptr && announce->type == BNode::STR && !announce->str.empty()) {
        meta.trackers.push_back(announce->str);
    }
    const BNode* list = root.find("announce-list");
    if (list != nullptr && list->type == BNode::LIST) {
        for (const BNode& tier : list->list) {
            if (tier.type != BNode::LIST) {
                continue;
            }
            for (const BNode& url : tier.list) {
                if (url.type == BNode::STR && !url.str.empty()) {
                    // 去重保序
                    bool dup = false;
                    for (const std::string& t : meta.trackers) {
                        if (t == url.str) {
                            dup = true;
                            break;
                        }
                    }
                    if (!dup) {
                        meta.trackers.push_back(url.str);
                    }
                }
            }
        }
    }
}

} // namespace

TorrentMeta ark_parse_torrent(const uint8_t* data, size_t len) {
    TorrentMeta meta;
    BNode root;
    size_t consumed = 0;
    int rc = bencode_parse(data, len, root, consumed);
    if (rc == BE_ERR_TRUNCATED) {
        meta.errorCode = TM_ERR_TRUNCATED;
        return meta;
    }
    if (rc != BE_OK || root.type != BNode::DICT) {
        meta.errorCode = TM_ERR_FORMAT;
        return meta;
    }

    const BNode* info = root.find("info");
    if (info == nullptr || info->type != BNode::DICT) {
        meta.errorCode = TM_ERR_NOT_FOUND;
        return meta;
    }

    // info_hash = SHA-1(info 字典原始字节)
    if (info->rawStart >= info->rawEnd || info->rawEnd > len) {
        meta.errorCode = TM_ERR_INTERNAL;
        return meta;
    }
    meta.infoHashHex = sha1_hex(data + info->rawStart, info->rawEnd - info->rawStart);

    const BNode* nameNode = info->find("name.utf-8");
    if (nameNode == nullptr || nameNode->type != BNode::STR) {
        nameNode = info->find("name");
    }
    if (nameNode != nullptr && nameNode->type == BNode::STR) {
        meta.name = nameNode->str;
    }

    const BNode* pieceLen = info->find("piece length");
    if (pieceLen != nullptr && pieceLen->type == BNode::INT && pieceLen->i > 0) {
        meta.pieceLength = static_cast<uint64_t>(pieceLen->i);
    } else {
        meta.errorCode = TM_ERR_NOT_FOUND;
        return meta;
    }

    const BNode* piecesNode = info->find("pieces");
    if (piecesNode != nullptr && piecesNode->type == BNode::STR) {
        meta.pieces.assign(piecesNode->str.begin(), piecesNode->str.end());
        if (meta.pieces.size() % 20 != 0) {
            meta.errorCode = TM_ERR_FORMAT;
            return meta;
        }
        meta.pieceCount = meta.pieces.size() / 20;
    } else {
        meta.errorCode = TM_ERR_NOT_FOUND;
        return meta;
    }

    const BNode* files = info->find("files");
    if (files != nullptr && files->type == BNode::LIST) {
        // 多文件种子
        for (const BNode& f : files->list) {
            if (f.type != BNode::DICT) {
                continue;
            }
            TorrentFileEntry entry;
            const BNode* lenNode = f.find("length");
            if (lenNode != nullptr && lenNode->type == BNode::INT) {
                entry.length = static_cast<uint64_t>(lenNode->i > 0 ? lenNode->i : 0);
            }
            const BNode* pathNode = f.find("path.utf-8");
            if (pathNode == nullptr || pathNode->type != BNode::LIST) {
                pathNode = f.find("path");
            }
            if (pathNode != nullptr && pathNode->type == BNode::LIST) {
                for (const BNode& seg : pathNode->list) {
                    if (seg.type == BNode::STR) {
                        entry.path.push_back(seg.str);
                    }
                }
            }
            meta.size += entry.length;
            meta.files.push_back(std::move(entry));
        }
    } else {
        // 单文件种子
        TorrentFileEntry entry;
        const BNode* lenNode = info->find("length");
        if (lenNode != nullptr && lenNode->type == BNode::INT) {
            entry.length = static_cast<uint64_t>(lenNode->i > 0 ? lenNode->i : 0);
        }
        entry.path.push_back(meta.name);
        meta.size = entry.length;
        meta.files.push_back(std::move(entry));
    }

    const BNode* priv = info->find("private");
    meta.isPrivate = priv != nullptr && priv->type == BNode::INT && priv->i == 1;

    collectTrackers(root, meta);
    meta.errorCode = TM_OK;
    return meta;
}

} // namespace ark