// ArkSpeed 原生内核 - URL 结构化解析（纯函数，零 NAPI 依赖）
// 对应设计文档 §3.5（core/url_parse.cpp），需求 FR-0101/0102
#ifndef ARKSPEED_CORE_URL_PARSE_H
#define ARKSPEED_CORE_URL_PARSE_H

#include <string>

namespace ark {

// 与 Index.d.ts NativeErrCode 对齐的错误码
constexpr int URL_OK = 0;
constexpr int URL_ERR_FORMAT = 2001;     // 格式非法（缺少 scheme:// 等）
constexpr int URL_ERR_TRUNCATED = 2002;  // 不完整（host 为空等）

struct UrlParsed {
    std::string scheme;   // 归一小写：http/https/ftp/ftps/unknown
    std::string host;
    int port = 0;         // 已应用默认端口：ftp→21、ftps→990、http→80、https→443
    std::string path;     // percent-decode 后路径
    std::string rawPath;  // 原始路径
    std::string query;    // 不含 '?'
    std::string user;     // 无则空串
    std::string password; // 无则空串
    int errorCode = URL_OK;
};

// 解析 URL。非法输入返回 errorCode != URL_OK，不抛异常。
UrlParsed ark_parse_url(const std::string& url);

// percent-decode（非法序列原样保留）
std::string ark_url_decode(const std::string& s);

} // namespace ark

#endif // ARKSPEED_CORE_URL_PARSE_H