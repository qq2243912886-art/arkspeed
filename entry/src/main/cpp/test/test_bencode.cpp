// bencode 解析/编码测试（设计文档 §10.3.2）
#include <cstring>
#include <string>
#include <vector>

#include "../core/bencode.h"
#include "test_util.h"

namespace ark_test {

namespace {

std::string dictStr(const ark::BNode& d, const char* key) {
    const ark::BNode* v = d.find(key);
    return v != nullptr ? v->str : std::string("<missing>");
}

} // namespace

void testBencode() {
    std::printf("[test_bencode]\n");

    // TC-B01：字符串
    {
        ark::BNode out;
        size_t consumed = 0;
        CHECK_EQ(ark::bencode_parse_all((const uint8_t*)"4:spam", 6, out), ark::BE_OK, "TC-B01 parse rc");
        CHECK_TRUE(out.type == ark::BNode::STR && out.str == "spam", "TC-B01 value");
        CHECK_EQ(consumed, 6, "TC-B01 consumed");
    }

    // TC-B02：整数
    {
        ark::BNode out;
        CHECK_EQ(ark::bencode_parse_all((const uint8_t*)"i42e", 4, out), ark::BE_OK, "TC-B02a parse");
        CHECK_TRUE(out.type == ark::BNode::INT && out.i == 42, "TC-B02a value 42");
        ark::BNode out2;
        CHECK_EQ(ark::bencode_parse_all((const uint8_t*)"i-42e", 5, out2), ark::BE_OK, "TC-B02b parse");
        CHECK_TRUE(out2.type == ark::BNode::INT && out2.i == -42, "TC-B02b value -42");
    }

    // TC-B03：列表
    {
        ark::BNode out;
        CHECK_EQ(ark::bencode_parse_all((const uint8_t*)"l4:spami42ee", 12, out), ark::BE_OK, "TC-B03 parse");
        CHECK_TRUE(out.type == ark::BNode::LIST && out.list.size() == 2 &&
                   out.list[0].str == "spam" && out.list[1].i == 42, "TC-B03 value");
    }

    // TC-B04：字典
    {
        ark::BNode out;
        CHECK_EQ(ark::bencode_parse_all((const uint8_t*)"d3:bar4:spam3:fooi42ee", 22, out), ark::BE_OK,
                 "TC-B04 parse");
        CHECK_TRUE(out.type == ark::BNode::DICT && out.dict.size() == 2 &&
                   dictStr(out, "bar") == "spam" && out.find("foo") != nullptr &&
                   out.find("foo")->i == 42, "TC-B04 value");
    }

    // TC-B05：截断 → E_TRUNCATED(2002)
    {
        ark::BNode out;
        CHECK_EQ(ark::bencode_parse_all((const uint8_t*)"4:spa", 5, out), 2002, "TC-B05 truncated");
        ark::BNode out2;
        CHECK_EQ(ark::bencode_parse_all((const uint8_t*)"l4:spam", 7, out2), 2002, "TC-B05b truncated list");
    }

    // TC-B06：非法结构 → E_FORMAT(2001)
    {
        ark::BNode out;
        CHECK_EQ(ark::bencode_parse_all((const uint8_t*)"i4 2e", 5, out), 2001, "TC-B06a bad int");
        ark::BNode out2;
        CHECK_EQ(ark::bencode_parse_all((const uint8_t*)"d4:inf", 6, out2), 2002, "TC-B06b bad dict");
        ark::BNode out3;
        CHECK_EQ(ark::bencode_parse_all((const uint8_t*)"x", 1, out3), 2001, "TC-B06c unknown tag");
        ark::BNode out4;
        CHECK_EQ(ark::bencode_parse_all((const uint8_t*)"06:ab", 5, out4), 2001, "TC-B06d leading zero");
    }

    // TC-B07：encodeBencode({foo:42}) → d3:fooi42ee；往返一致
    {
        ark::BNode dict = ark::bdict();
        dict.dict.emplace_back("foo", ark::bint(42));
        std::string encoded = ark::bencode_encode(dict);
        CHECK_EQ_STR(encoded, "d3:fooi42ee", "TC-B07 encode dict");

        ark::BNode list = ark::blist();
        list.list.push_back(ark::bstr("spam"));
        list.list.push_back(ark::bint(42));
        CHECK_EQ_STR(ark::bencode_encode(list), "l4:spami42ee", "TC-B07b encode list");

        // 往返：parse(encode(x)) == x
        ark::BNode back;
        size_t consumed = 0;
        CHECK_EQ(ark::bencode_parse((const uint8_t*)encoded.data(), encoded.size(), back, consumed),
                 ark::BE_OK, "TC-B07c roundtrip parse");
        CHECK_TRUE(back.type == ark::BNode::DICT && back.find("foo") != nullptr &&
                   back.find("foo")->i == 42, "TC-B07c roundtrip value");
    }

    // rawStart/rawEnd 语义（info 字典原始字节区间提取，支撑 info_hash）
    {
        const char* data = "d4:infod4:name4:aaaae5:otheri1ee";
        size_t len = std::strlen(data);
        ark::BNode root;
        CHECK_EQ(ark::bencode_parse_all((const uint8_t*)data, len, root), ark::BE_OK, "raw-range parse");
        const ark::BNode* info = root.find("info");
        CHECK_TRUE(info != nullptr && info->rawStart < info->rawEnd &&
                   info->rawStart < len && info->rawEnd <= len, "raw-range bounds");
        if (info != nullptr && info->rawEnd > info->rawStart) {
            std::string slice(reinterpret_cast<const char*>(data) + info->rawStart,
                              info->rawEnd - info->rawStart);
            CHECK_EQ_STR(slice, "d4:name4:aaaae", "raw-range exact bytes");
        }
    }
}

} // namespace ark_test