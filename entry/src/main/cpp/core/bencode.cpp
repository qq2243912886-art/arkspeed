// ArkSpeed 原生内核 - bencode 实现
#include "bencode.h"

#include <cstdlib>

namespace ark {

namespace {

constexpr int64_t MAX_DEPTH = 64;

struct Parser {
    const uint8_t* data;
    size_t len;
    size_t pos = 0;
    int depth = 0;

    bool eof() const { return pos >= len; }
    uint8_t peek() const { return data[pos]; }

    int parse(BNode& out) {
        if (depth > MAX_DEPTH) {
            return BE_ERR_FORMAT;
        }
        if (eof()) {
            return BE_ERR_TRUNCATED;
        }
        out.rawStart = pos;
        uint8_t c = peek();
        int rc;
        if (c == 'i') {
            out.type = BNode::INT;
            rc = parseInt(out);
        } else if (c >= '0' && c <= '9') {
            out.type = BNode::STR;
            rc = parseStr(out);
        } else if (c == 'l') {
            out.type = BNode::LIST;
            rc = parseList(out);
        } else if (c == 'd') {
            out.type = BNode::DICT;
            rc = parseDict(out);
        } else {
            return BE_ERR_FORMAT;
        }
        if (rc != BE_OK) {
            return rc;
        }
        out.rawEnd = pos;
        return BE_OK;
    }

    int parseInt(BNode& out) {
        ++pos; // 跳过 'i'
        size_t start = pos;
        bool negative = false;
        if (!eof() && peek() == '-') {
            negative = true;
            ++pos;
        }
        if (eof() || peek() < '0' || peek() > '9') {
            return BE_ERR_FORMAT; // i4 2e / i-e 等
        }
        // 前导零禁止（i0e 合法）
        if (peek() == '0' && pos + 1 < len && data[pos + 1] >= '0' && data[pos + 1] <= '9') {
            return BE_ERR_FORMAT;
        }
        while (!eof() && peek() >= '0' && peek() <= '9') {
            ++pos;
        }
        if (eof() || peek() != 'e') {
            return BE_ERR_TRUNCATED;
        }
        std::string num(reinterpret_cast<const char*>(data + start), pos - start);
        ++pos; // 跳过 'e'
        out.i = std::strtoll(num.c_str(), nullptr, 10);
        if (negative) {
            out.i = -out.i;
        }
        return BE_OK;
    }

    int parseStr(BNode& out) {
        size_t start = pos;
        while (!eof() && peek() >= '0' && peek() <= '9') {
            ++pos;
        }
        if (eof() || peek() != ':') {
            return start == pos ? BE_ERR_FORMAT : BE_ERR_TRUNCATED;
        }
        std::string num(reinterpret_cast<const char*>(data + start), pos - start);
        if (num.size() > 1 && num[0] == '0') {
            return BE_ERR_FORMAT; // 前导零长度
        }
        uint64_t strLen = std::strtoull(num.c_str(), nullptr, 10);
        ++pos; // 跳过 ':'
        if (strLen > static_cast<uint64_t>(len - pos)) {
            return BE_ERR_TRUNCATED; // 4:spa
        }
        out.str.assign(reinterpret_cast<const char*>(data + pos), static_cast<size_t>(strLen));
        pos += static_cast<size_t>(strLen);
        return BE_OK;
    }

    int parseList(BNode& out) {
        ++pos; // 跳过 'l'
        ++depth;
        while (true) {
            if (eof()) {
                --depth;
                return BE_ERR_TRUNCATED;
            }
            if (peek() == 'e') {
                ++pos;
                break;
            }
            BNode child;
            int rc = parse(child);
            if (rc != BE_OK) {
                --depth;
                return rc;
            }
            out.list.push_back(std::move(child));
        }
        --depth;
        return BE_OK;
    }

    int parseDict(BNode& out) {
        ++pos; // 跳过 'd'
        ++depth;
        while (true) {
            if (eof()) {
                --depth;
                return BE_ERR_TRUNCATED;
            }
            if (peek() == 'e') {
                ++pos;
                break;
            }
            if (peek() < '0' || peek() > '9') {
                --depth;
                return BE_ERR_FORMAT; // 键必须为字节串
            }
            BNode keyNode;
            keyNode.type = BNode::STR;
            int rc = parseStr(keyNode);
            if (rc != BE_OK) {
                --depth;
                return rc;
            }
            BNode value;
            rc = parse(value);
            if (rc != BE_OK) {
                --depth;
                return rc;
            }
            out.dict.emplace_back(keyNode.str, std::move(value));
        }
        --depth;
        return BE_OK;
    }
};

void encodeNode(const BNode& v, std::string& out) {
    switch (v.type) {
        case BNode::STR: {
            out += std::to_string(v.str.size());
            out.push_back(':');
            out += v.str;
            break;
        }
        case BNode::INT: {
            out.push_back('i');
            out += std::to_string(v.i);
            out.push_back('e');
            break;
        }
        case BNode::LIST: {
            out.push_back('l');
            for (const BNode& c : v.list) {
                encodeNode(c, out);
            }
            out.push_back('e');
            break;
        }
        case BNode::DICT: {
            out.push_back('d');
            for (const auto& kv : v.dict) {
                out += std::to_string(kv.first.size());
                out.push_back(':');
                out += kv.first;
                encodeNode(kv.second, out);
            }
            out.push_back('e');
            break;
        }
        default:
            break;
    }
}

} // namespace

const BNode* BNode::find(const std::string& key) const {
    for (const auto& kv : dict) {
        if (kv.first == key) {
            return &kv.second;
        }
    }
    return nullptr;
}

int bencode_parse(const uint8_t* data, size_t len, BNode& out, size_t& consumed) {
    Parser p;
    p.data = data;
    p.len = len;
    int rc = p.parse(out);
    consumed = rc == BE_OK ? p.pos : 0;
    return rc;
}

int bencode_parse_all(const uint8_t* data, size_t len, BNode& out) {
    Parser p;
    p.data = data;
    p.len = len;
    int rc = p.parse(out);
    if (rc != BE_OK) {
        return rc;
    }
    if (p.pos != len) {
        return BE_ERR_FORMAT; // 尾部有多余数据
    }
    return BE_OK;
}

BNode bstr(const std::string& s) {
    BNode n;
    n.type = BNode::STR;
    n.str = s;
    return n;
}

BNode bint(int64_t v) {
    BNode n;
    n.type = BNode::INT;
    n.i = v;
    return n;
}

BNode blist() {
    BNode n;
    n.type = BNode::LIST;
    return n;
}

BNode bdict() {
    BNode n;
    n.type = BNode::DICT;
    return n;
}

std::string bencode_encode(const BNode& v) {
    std::string out;
    encodeNode(v, out);
    return out;
}

} // namespace ark