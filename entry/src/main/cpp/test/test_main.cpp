// ArkSpeed host 测试入口 + 轻量断言 harness（无三方依赖）
// 用法：
//   g++ -std=c++17 -I./ -o arktspeed_test test/test_main.cpp test/test_sha1_md4.cpp \
//       test/test_bencode.cpp test/test_url.cpp test/test_peer_wire.cpp core/*.cpp
//   ./arktspeed_test
#include <cstdio>
#include <string>
#include <vector>

#include "test_util.h"

namespace ark_test {

int g_totalChecks = 0;
int g_failedChecks = 0;

// —— test_util.h 实现 ——

std::string sha1Incremental(const uint8_t* data, size_t len) {
    // 此处通过多次分段 update 验证增量接口（与一次性接口互为对照）
    extern std::string sha1IncrementalRef(const uint8_t*, size_t);
    return sha1IncrementalRef(data, len);
}

std::string md4HexOf2(const std::vector<uint8_t>& bytes) {
    return ark::md4_hex(bytes.data(), bytes.size());
}

std::vector<uint8_t> blockHashConcat(const std::vector<std::string>& hexList) {
    auto hexVal = [](char c) -> int {
        if (c >= '0' && c <= '9') return c - '0';
        if (c >= 'a' && c <= 'f') return c - 'a' + 10;
        return -1;
    };
    std::vector<uint8_t> out;
    out.reserve(hexList.size() * 16);
    for (const std::string& h : hexList) {
        for (size_t i = 0; i + 1 < h.size(); i += 2) {
            out.push_back(static_cast<uint8_t>(hexVal(h[i]) * 16 + hexVal(h[i + 1])));
        }
    }
    return out;
}

} // namespace ark_test

// 增量 SHA-1 参照实现（调用 core 增量接口分段喂入）
#include "../core/sha1.h"

std::string sha1IncrementalRef(const uint8_t* data, size_t len) {
    ark::Sha1Ctx ctx;
    ark::sha1_init(ctx);
    // 分段大小 997（刻意非 16/64 倍数，压测缓冲边界）
    size_t pos = 0;
    while (pos < len) {
        size_t take = len - pos;
        if (take > 997) {
            take = 997;
        }
        ark::sha1_update(ctx, data + pos, take);
        pos += take;
    }
    uint8_t digest[20];
    ark::sha1_final(ctx, digest);
    static const char* hexDigits = "0123456789abcdef";
    std::string out;
    for (size_t i = 0; i < 20; ++i) {
        out.push_back(hexDigits[digest[i] >> 4]);
        out.push_back(hexDigits[digest[i] & 0x0F]);
    }
    return out;
}

// 各测试文件入口
namespace ark_test {
void testSha1Md4();
void testBencode();
void testUrl();
void testPeerWire();
} // namespace ark_test

int main() {
    std::printf("=== ArkSpeed core unit tests ===\n");
    ark_test::testSha1Md4();
    ark_test::testBencode();
    ark_test::testUrl();
    ark_test::testPeerWire();
    std::printf("=== %d checks, %d failed ===\n", ark_test::g_totalChecks, ark_test::g_failedChecks);
    return ark_test::g_failedChecks == 0 ? 0 : 1;
}