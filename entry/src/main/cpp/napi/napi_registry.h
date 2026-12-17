// ArkSpeed NAPI 绑定 - 导出函数表集中声明
// 所有导出接口在此集中登记（设计文档 §3.1），实现分布在各 napi_*.cpp
#ifndef ARKSPEED_NAPI_REGISTRY_H
#define ARKSPEED_NAPI_REGISTRY_H

#include "napi/native_api.h"

namespace ark {

// 各绑定文件的 Init 片段：向 desc 数组追加条目。数组容量在 arktspeed_module.cpp 固定。
constexpr size_t NAPI_MAX_EXPORTS = 32;

// 各 napi_*.cpp 提供的追加函数
size_t AppendUrlParseExports(napi_property_descriptor* desc, size_t used);
size_t AppendSha1Exports(napi_property_descriptor* desc, size_t used);
size_t AppendMd4Ed2kExports(napi_property_descriptor* desc, size_t used);
size_t AppendBencodeExports(napi_property_descriptor* desc, size_t used);
size_t AppendTorrentExports(napi_property_descriptor* desc, size_t used);
size_t AppendTrackerExports(napi_property_descriptor* desc, size_t used);
size_t AppendPeerWireExports(napi_property_descriptor* desc, size_t used);

// —— 通用绑定工具（arktspeed_module.cpp 提供）——
// 读取第 0 个参数为 ArrayBuffer/TypedArray 的数据指针与长度
bool GetArgData(napi_env env, napi_callback_info info, const uint8_t** data, size_t* len);

// 读取第 0 个参数为 string
bool GetArgString(napi_env env, napi_callback_info info, std::string& out);

// 读取第 0 个参数为 string 数组
bool GetArgStringArray(napi_env env, napi_callback_info info, std::vector<std::string>& out);

// 构造 NativeResult 成功分支 { ok: true, value }
napi_value MakeOkResult(napi_env env, napi_value value);

// 构造 NativeResult 失败分支 { ok: false, code, message }
napi_value MakeErrResult(napi_env env, int code, const std::string& message);

// 抛出 ArkSpeedNativeError（构造类接口参数非法场景）
void ThrowNativeError(napi_env env, int code, const std::string& message);

// 字符串 → napi_value
napi_value MakeString(napi_env env, const std::string& s);

// ArrayBuffer → napi_value
napi_value MakeArrayBuffer(napi_env env, const void* data, size_t len);

// Uint8Array → napi_value
napi_value MakeUint8Array(napi_env env, const void* data, size_t len);

} // namespace ark

#endif // ARKSPEED_NAPI_REGISTRY_H