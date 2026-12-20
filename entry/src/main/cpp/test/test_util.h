// host 测试共用工具
#ifndef ARKSPEED_TEST_UTIL_H
#define ARKSPEED_TEST_UTIL_H

#include <cstdio>
#include <cstdint>
#include <string>
#include <vector>

#include "../core/md4.h"

namespace ark_test {

extern int g_totalChecks;
extern int g_failedChecks;

inline void reportCheck(bool ok, const char* file, int line, const std::string& what) {
    ++g_totalChecks;
    if (!ok) {
        ++g_failedChecks;
        std::printf("  [FAIL] %s:%d  %s\n", file, line, what.c_str());
    }
}

#define CHECK_TRUE(cond, what) ark_test::reportCheck((cond), __FILE__, __LINE__, (what))
template <typename T>
inline std::string checkValueToString(const T& value) {
    return std::to_string(value);
}

inline std::string checkValueToString(const std::string& value) {
    return value;
}

inline std::string checkValueToString(const char* value) {
    return value == nullptr ? std::string() : std::string(value);
}

#define CHECK_EQ(actual, expect, what) \
    ark_test::reportCheck((actual) == (expect), __FILE__, __LINE__, \
                          std::string(what) + " expected=" + ark_test::checkValueToString(expect) + \
                          " actual=" + ark_test::checkValueToString(actual))
#define CHECK_EQ_STR(actual, expect, what) \
    ark_test::reportCheck((actual) == (expect), __FILE__, __LINE__, \
                          std::string(what) + " expected=" + (expect) + " actual=" + (actual))

// 增量方式计算 SHA-1 hex（用于一致性断言，避免与被测一次性实现互相引用）
std::string sha1Incremental(const uint8_t* data, size_t len);

// 两个块哈希列表的 16 字节二进制串接后的 MD4 hex
std::string md4HexOf2(const std::vector<uint8_t>& bytes);

// 块哈希 hex 列表 → 二进制串接
std::vector<uint8_t> blockHashConcat(const std::vector<std::string>& hexList);

} // namespace ark_test

#endif // ARKSPEED_TEST_UTIL_H