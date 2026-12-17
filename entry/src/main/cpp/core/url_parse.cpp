// ArkSpeed 原生内核 - URL 解析实现
// 支持：scheme://user:pass@host[:port]/path?query，IPv6 [2001:db8::1] 形式
#include "url_parse.h"

#include <cstdlib>
#include <cctype>

namespace ark {

namespace {

bool isSchemeChar(unsigned char c) {
    return std::isalnum(c) || c == '+' || c == '-' || c == '.';
}

std::string toLower(const std::string& s) {
    std::string out = s;
    for (char& c : out) {
        c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    }
    return out;
}

} // namespace

std::string ark_url_decode(const std::string& s) {
    std::string out;
    out.reserve(s.size());
    for (size_t i = 0; i < s.size(); ++i) {
        if (s[i] == '%' && i + 2 < s.size() &&
            std::isxdigit(static_cast<unsigned char>(s[i + 1])) &&
            std::isxdigit(static_cast<unsigned char>(s[i + 2]))) {
            auto hexVal = [](char c) -> int {
                if (c >= '0' && c <= '9') return c - '0';
                if (c >= 'a' && c <= 'f') return c - 'a' + 10;
                if (c >= 'A' && c <= 'F') return c - 'A' + 10;
                return -1;
            };
            out.push_back(static_cast<char>(hexVal(s[i + 1]) * 16 + hexVal(s[i + 2])));
            i += 2;
        } else {
            out.push_back(s[i]);
        }
    }
    return out;
}

UrlParsed ark_parse_url(const std::string& url) {
    UrlParsed r;
    // 1. scheme://
    const std::string sep = "://";
    size_t schemeEnd = url.find(sep);
    if (schemeEnd == std::string::npos || schemeEnd == 0) {
        r.errorCode = URL_ERR_FORMAT;
        return r;
    }
    std::string scheme = url.substr(0, schemeEnd);
    for (char c : scheme) {
        if (!isSchemeChar(static_cast<unsigned char>(c))) {
            r.errorCode = URL_ERR_FORMAT;
            return r;
        }
    }
    r.scheme = toLower(scheme);

    // 2. authority 到第一个 '/' 或 '?'
    size_t rest = schemeEnd + sep.size();
    size_t authorityEnd = url.size();
    for (size_t i = rest; i < url.size(); ++i) {
        if (url[i] == '/' || url[i] == '?') {
            authorityEnd = i;
            break;
        }
    }
    std::string authority = url.substr(rest, authorityEnd - rest);
    if (authority.empty()) {
        r.errorCode = URL_ERR_TRUNCATED;
        return r;
    }

    // 3. 凭据 user:pass@（最后一个 @，且必须在 IPv6 ']' 之前才视作凭据分隔）
    size_t atPos = authority.rfind('@');
    size_t closeBracket = authority.rfind(']');
    if (atPos != std::string::npos && (closeBracket == std::string::npos || atPos < closeBracket)) {
        std::string cred = authority.substr(0, atPos);
        authority = authority.substr(atPos + 1);
        size_t colon = cred.find(':');
        if (colon == std::string::npos) {
            r.user = ark_url_decode(cred);
        } else {
            r.user = ark_url_decode(cred.substr(0, colon));
            r.password = ark_url_decode(cred.substr(colon + 1));
        }
    }

    // 4. host[:port]，IPv6 [..]
    if (!authority.empty() && authority[0] == '[') {
        size_t closeB = authority.find(']');
        if (closeB == std::string::npos) {
            r.errorCode = URL_ERR_TRUNCATED;
            return r;
        }
        r.host = authority.substr(1, closeB - 1); // 保留冒号形式，不含方括号
        std::string portPart = authority.substr(closeB + 1);
        if (!portPart.empty()) {
            if (portPart[0] != ':') {
                r.errorCode = URL_ERR_FORMAT;
                return r;
            }
            r.port = std::atoi(portPart.c_str() + 1);
        }
    } else {
        size_t colon = authority.rfind(':');
        if (colon != std::string::npos && colon + 1 < authority.size()) {
            std::string hostPart = authority.substr(0, colon);
            std::string portPart = authority.substr(colon + 1);
            bool allDigits = !portPart.empty();
            for (char c : portPart) {
                if (!std::isdigit(static_cast<unsigned char>(c))) {
                    allDigits = false;
                    break;
                }
            }
            if (allDigits) {
                r.host = hostPart;
                r.port = std::atoi(portPart.c_str());
            } else {
                r.host = authority; // 整体视作 host（裸 IPv6 不带括号场景）
            }
        } else {
            r.host = authority;
        }
    }
    if (r.host.empty()) {
        r.errorCode = URL_ERR_TRUNCATED;
        return r;
    }

    // 5. 默认端口
    if (r.port == 0) {
        if (r.scheme == "http") r.port = 80;
        else if (r.scheme == "https") r.port = 443;
        else if (r.scheme == "ftp") r.port = 21;
        else if (r.scheme == "ftps") r.port = 990;
    }

    // 6. path / query
    if (authorityEnd < url.size() && url[authorityEnd] == '/') {
        size_t qPos = url.find('?', authorityEnd);
        if (qPos == std::string::npos) {
            r.rawPath = url.substr(authorityEnd);
        } else {
            r.rawPath = url.substr(authorityEnd, qPos - authorityEnd);
            r.query = url.substr(qPos + 1);
        }
    } else if (authorityEnd < url.size() && url[authorityEnd] == '?') {
        r.query = url.substr(authorityEnd + 1);
    } else {
        r.rawPath = "/";
    }
    if (r.rawPath.empty()) {
        r.rawPath = "/";
    }
    r.path = ark_url_decode(r.rawPath);
    return r;
}

} // namespace ark