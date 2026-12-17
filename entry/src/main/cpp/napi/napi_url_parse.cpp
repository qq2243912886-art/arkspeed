// ArkSpeed NAPI - parseUrl 绑定
#include "napi/native_api.h"

#include "../core/url_parse.h"
#include "napi_registry.h"

namespace ark {

static napi_value ParseUrl(napi_env env, napi_callback_info info) {
    std::string url;
    if (!GetArgString(env, info, url)) {
        return MakeErrResult(env, 1001, "argument must be a string");
    }
    UrlParsed r = ark_parse_url(url);
    if (r.errorCode != URL_OK) {
        const char* msg = r.errorCode == URL_ERR_FORMAT
            ? "invalid url format" : "url is incomplete";
        return MakeErrResult(env, r.errorCode, msg);
    }
    napi_value obj;
    napi_create_object(env, &obj);
    napi_set_named_property(env, obj, "scheme", MakeString(env, r.scheme));
    napi_set_named_property(env, obj, "host", MakeString(env, r.host));
    napi_value port;
    napi_create_int32(env, r.port, &port);
    napi_set_named_property(env, obj, "port", port);
    napi_set_named_property(env, obj, "path", MakeString(env, r.path));
    napi_set_named_property(env, obj, "rawPath", MakeString(env, r.rawPath));
    napi_set_named_property(env, obj, "query", MakeString(env, r.query));
    napi_set_named_property(env, obj, "user", MakeString(env, r.user));
    napi_set_named_property(env, obj, "password", MakeString(env, r.password));
    return MakeOkResult(env, obj);
}

size_t AppendUrlParseExports(napi_property_descriptor* desc, size_t used) {
    desc[used++] = {"parseUrl", nullptr, ParseUrl, nullptr, nullptr, nullptr,
                    static_cast<napi_property_attributes>(napi_default), nullptr};
    return used;
}

} // namespace ark