// URL 解析测试（设计文档 §10.3.3）
#include "../core/url_parse.h"
#include "test_util.h"

namespace ark_test {

void testUrl() {
    std::printf("[test_url]\n");

    // TC-U01：凭据 + 自定义端口
    {
        ark::UrlParsed r = ark::ark_parse_url("ftp://user:pass@h.com:2121/d/f.zip");
        CHECK_EQ(r.errorCode, ark::URL_OK, "TC-U01 rc");
        CHECK_TRUE(r.scheme == "ftp" && r.host == "h.com" && r.port == 2121, "TC-U01 host/port");
        CHECK_TRUE(r.user == "user" && r.password == "pass", "TC-U01 credentials");
        CHECK_TRUE(r.path == "/d/f.zip", "TC-U01 path");
    }

    // TC-U02：ftp 默认端口 21
    CHECK_EQ(ark::ark_parse_url("ftp://h.com/d/f.zip").port, 21, "TC-U02 ftp default port");

    // TC-U03：ftps 默认端口 990
    CHECK_EQ(ark::ark_parse_url("ftps://h.com/d/f.zip").port, 990, "TC-U03 ftps default port");

    // TC-U04：percent-decode path + query 保留
    {
        ark::UrlParsed r = ark::ark_parse_url("https://e.com/a%20b.mp4?x=1");
        CHECK_EQ(r.errorCode, ark::URL_OK, "TC-U04 rc");
        CHECK_TRUE(r.path == "/a b.mp4", "TC-U04 decoded path");
        CHECK_TRUE(r.rawPath == "/a%20b.mp4", "TC-U04 raw path");
        CHECK_TRUE(r.query == "x=1", "TC-U04 query");
    }

    // TC-U05：IPv6 host
    {
        ark::UrlParsed r = ark::ark_parse_url("http://[2001:db8::1]:8080/f");
        CHECK_EQ(r.errorCode, ark::URL_OK, "TC-U05 rc");
        CHECK_TRUE(r.host == "2001:db8::1" && r.port == 8080, "TC-U05 ipv6 host");
    }

    // TC-U06：非法 URL → E_FORMAT
    CHECK_EQ(ark::ark_parse_url("::::not-a-url").errorCode, ark::URL_ERR_FORMAT, "TC-U06 format error");

    // 补充：http/https 默认端口、无路径 URL、空 host
    CHECK_EQ(ark::ark_parse_url("http://a.com/x").port, 80, "http default port");
    CHECK_EQ(ark::ark_parse_url("https://a.com/x").port, 443, "https default port");
    CHECK_EQ_STR(ark::ark_parse_url("http://a.com").rawPath, "/", "no path → /");
    CHECK_EQ(ark::ark_parse_url("http://").errorCode, ark::URL_ERR_TRUNCATED, "empty host truncated");
}

} // namespace ark_test