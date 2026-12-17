// SHA-1 / MD4 / eD2k 标准向量测试（设计文档 §10.3.1）
#include <cstdint>
#include <cstring>
#include <string>
#include <vector>

#include "../core/sha1.h"
#include "../core/md4.h"
#include "../core/ed2k_hash.h"
#include "test_util.h"

namespace ark_test {

void testSha1Md4() {
    std::printf("[test_sha1_md4]\n");

    // TC-C01~C03：SHA-1 标准向量
    CHECK_EQ_STR(ark::sha1_hex((const uint8_t*)"abc", 3),
                 "a9993e364706816aba3e25717850c26c9cd0d89d", "TC-C01 SHA-1(abc)");
    CHECK_EQ_STR(ark::sha1_hex(nullptr, 0),
                 "da39a3ee5e6b4b0d3255bfef95601890afd80709", "TC-C02 SHA-1(empty)");
    CHECK_EQ_STR(ark::sha1_hex((const uint8_t*)"The quick brown fox jumps over the lazy dog", 43),
                 "2fd4e1c67a2d28fced849ee1bb76e7391b93eb12", "TC-C03 SHA-1(fox)");

    // TC-C04：增量接口与一次性接口一致性（64 字节边界 / 55 字节 padding 边界）
    {
        std::vector<uint8_t> buf64(64);
        for (size_t i = 0; i < buf64.size(); ++i) {
            buf64[i] = static_cast<uint8_t>(i);
        }
        CHECK_EQ_STR(ark::sha1_hex(buf64.data(), buf64.size()),
                     sha1Incremental(buf64.data(), buf64.size()), "TC-C04a 64B block");
        std::vector<uint8_t> buf55(55);
        for (size_t i = 0; i < buf55.size(); ++i) {
            buf55[i] = static_cast<uint8_t>(200 + i);
        }
        CHECK_EQ_STR(ark::sha1_hex(buf55.data(), buf55.size()),
                     sha1Incremental(buf55.data(), buf55.size()), "TC-C04b 55B padding edge");
        // 1 MiB 随机样式的确定性数据一致性（16 MiB 上限内的代表性规模）
        std::vector<uint8_t> big(1024 * 1024);
        uint32_t seed = 12345;
        for (size_t i = 0; i < big.size(); ++i) {
            seed = seed * 1103515245u + 12345u;
            big[i] = static_cast<uint8_t>((seed >> 16) & 0xFF);
        }
        CHECK_EQ_STR(ark::sha1_hex(big.data(), big.size()),
                     sha1Incremental(big.data(), big.size()), "TC-C04c 1MiB incremental");
    }

    // TC-C05~C10：MD4 RFC 1320 标准向量
    CHECK_EQ_STR(ark::md4_hex(nullptr, 0),
                 "31d6cfe0d16ae931b73c59d7e0c089c0", "TC-C05 MD4(empty)");
    CHECK_EQ_STR(ark::md4_hex((const uint8_t*)"a", 1),
                 "bde52cb31de33e46245e05fbdbd6fb24", "TC-C06 MD4(a)");
    CHECK_EQ_STR(ark::md4_hex((const uint8_t*)"abc", 3),
                 "a448017aaf21d8525fc10ae01aa6ff4d", "TC-C07 MD4(abc)");
    CHECK_EQ_STR(ark::md4_hex((const uint8_t*)"message digest", 14),
                 "d9130a1376e9c3fc7784fe830c0e3cba", "TC-C08 MD4(message digest)");
    CHECK_EQ_STR(ark::md4_hex((const uint8_t*)"abcdefghijklmnopqrstuvwxyz", 26),
                 "d79e1c308aa5bbcdeea8ed63df412da9", "TC-C09 MD4(alphabet)");
    CHECK_EQ_STR(ark::md4_hex((const uint8_t*)"12345678901234567890123456789012345678901234567890123456789012345678901234567890", 80),
                 "e33b4ddc9c38ed2fdf9b34294a07486f", "TC-C10 MD4(RFC set 4)");

    // TC-C11：eD2k 空文件
    CHECK_EQ_STR(ark::ed2k_final_hash({}, 0),
                 "31d6cfe0d16ae931b73c59d7e0c089c0", "TC-C11 eD2k empty file");

    // TC-C12：单块文件（内容 abc）→ 终哈希 = MD4(abc)
    {
        std::vector<std::string> one = { ark::md4_hex((const uint8_t*)"abc", 3) };
        CHECK_EQ_STR(ark::ed2k_final_hash(one, 3),
                     "a448017aaf21d8525fc10ae01aa6ff4d", "TC-C12 eD2k single chunk");
    }

    // TC-C13：两块文件 → MD4(concat(MD4(b1), MD4(b2)))，自洽断言
    {
        std::vector<uint8_t> b1(ark::ED2K_CHUNK_SIZE, 'A');
        std::vector<uint8_t> b2(1000, 'B');
        std::vector<std::string> blocks = { ark::md4_hex(b1.data(), b1.size()),
                                            ark::md4_hex(b2.data(), b2.size()) };
        std::string expect = md4HexOf2(blockHashConcat(blocks));
        CHECK_EQ_STR(ark::ed2k_final_hash(blocks, ark::ED2K_CHUNK_SIZE + 1000),
                     expect, "TC-C13 eD2k two chunks");
    }

    // TC-C14：整除特例（size 恰为块大小整数倍）→ 追加空块后合并（aMule 对齐）
    {
        std::vector<uint8_t> b1(ark::ED2K_CHUNK_SIZE, 'C');
        std::vector<std::string> blocks = { ark::md4_hex(b1.data(), b1.size()) };
        // aMule 行为：追加 MD4("") 后按多块合并
        std::vector<std::string> withEmpty = blocks;
        withEmpty.push_back(ark::md4_hex(nullptr, 0));
        std::string expect = md4HexOf2(blockHashConcat(withEmpty));
        CHECK_EQ_STR(ark::ed2k_final_hash(blocks, ark::ED2K_CHUNK_SIZE),
                     expect, "TC-C14 eD2k exact multiple (aMule compat)");
    }

    // TC-C15：非法块哈希输入 → 空串（对应 E_INVALID_ARG）
    {
        std::vector<std::string> bad = { "not-a-hash" };
        CHECK_TRUE(ark::ed2k_final_hash(bad, 100).empty(), "TC-C15 invalid block hash rejected");
    }
}

} // namespace ark_test