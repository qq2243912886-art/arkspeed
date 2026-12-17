// ArkSpeed 原生内核 - bencode 解析/编码（BEP-3 编码规范）
// 字典保序（vector<pair>），节点携带原始字节区间用于 info_hash 提取（FR-0901）
#ifndef ARKSPEED_CORE_BENCODE_H
#define ARKSPEED_CORE_BENCODE_H

#include <cstdint>
#include <cstddef>
#include <string>
#include <utility>
#include <vector>

namespace ark {

// 与 Index.d.ts NativeErrCode 对齐
constexpr int BE_OK = 0;
constexpr int BE_ERR_FORMAT = 2001;     // 非法结构（i4 2e / d4:inf 等）
constexpr int BE_ERR_TRUNCATED = 2002;  // 提前结束（4:spa）
constexpr int BE_ERR_INTERNAL = 9001;   // 编码非法值等内部错误

struct BNode {
    enum Type { STR, INT, LIST, DICT };
    Type type = STR;
    std::string str;                                  // STR：二进制安全
    int64_t i = 0;                                    // INT
    std::vector<BNode> list;                          // LIST
    std::vector<std::pair<std::string, BNode>> dict;  // DICT：保序

    // 节点在输入 buffer 中的原始字节区间 [rawStart, rawEnd)
    size_t rawStart = 0;
    size_t rawEnd = 0;

    // 字典查找（键为字节串）
    const BNode* find(const std::string& key) const;
};

// 解析单个顶层 bencode 值（允许尾部有剩余字节，consumed 报告消费量）。
// 返回 BE_OK / BE_ERR_FORMAT / BE_ERR_TRUNCATED。
int bencode_parse(const uint8_t* data, size_t len, BNode& out, size_t& consumed);

// 解析整个 buffer，若尾部有多余非空白字节返回 BE_ERR_FORMAT。
int bencode_parse_all(const uint8_t* data, size_t len, BNode& out);

// bencode 编码。非法值（嵌套越界/未初始化类型）返回空串。
std::string bencode_encode(const BNode& v);

// 便捷构造
BNode bstr(const std::string& s);
BNode bint(int64_t v);
BNode blist();
BNode bdict();

} // namespace ark

#endif // ARKSPEED_CORE_BENCODE_H