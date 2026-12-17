// ArkSpeed NAPI - parseTorrentFile 绑定
#include "napi/native_api.h"

#include "../core/torrent_meta.h"
#include "napi_registry.h"

namespace ark {

namespace {

napi_value MakeFileEntry(napi_env env, const TorrentFileEntry& entry) {
    napi_value obj;
    napi_value pathArr;
    napi_create_array(env, &pathArr);
    for (size_t i = 0; i < entry.path.size(); ++i) {
        napi_set_element(env, pathArr, static_cast<uint32_t>(i), MakeString(env, entry.path[i]));
    }
    napi_create_object(env, &obj);
    napi_set_named_property(env, obj, "path", pathArr);
    napi_value len;
    napi_create_int64(env, static_cast<int64_t>(entry.length), &len);
    napi_set_named_property(env, obj, "length", len);
    return obj;
}

} // namespace

static napi_value ParseTorrentFile(napi_env env, napi_callback_info info) {
    const uint8_t* data = nullptr;
    size_t len = 0;
    if (!GetArgData(env, info, &data, &len)) {
        return MakeErrResult(env, 1001, "argument must be ArrayBuffer or Uint8Array");
    }
    TorrentMeta m = ark_parse_torrent(data, len);
    if (m.errorCode == TM_ERR_TRUNCATED) {
        return MakeErrResult(env, 2002, "torrent file truncated");
    }
    if (m.errorCode == TM_ERR_NOT_FOUND) {
        return MakeErrResult(env, 2005, "required field missing (info dictionary / pieces)");
    }
    if (m.errorCode != TM_OK) {
        return MakeErrResult(env, m.errorCode, "invalid torrent file");
    }

    napi_value obj;
    napi_create_object(env, &obj);
    napi_set_named_property(env, obj, "infoHashHex", MakeString(env, m.infoHashHex));
    napi_set_named_property(env, obj, "name", MakeString(env, m.name));
    napi_value size;
    napi_create_int64(env, static_cast<int64_t>(m.size), &size);
    napi_set_named_property(env, obj, "size", size);
    napi_value pieceLen;
    napi_create_int64(env, static_cast<int64_t>(m.pieceLength), &pieceLen);
    napi_set_named_property(env, obj, "pieceLength", pieceLen);
    napi_value pieceCount;
    napi_create_int64(env, static_cast<int64_t>(m.pieceCount), &pieceCount);
    napi_set_named_property(env, obj, "pieceCount", pieceCount);
    napi_set_named_property(env, obj, "pieces", MakeUint8Array(env, m.pieces.data(), m.pieces.size()));

    napi_value files;
    napi_create_array(env, &files);
    for (size_t i = 0; i < m.files.size(); ++i) {
        napi_set_element(env, files, static_cast<uint32_t>(i), MakeFileEntry(env, m.files[i]));
    }
    napi_set_named_property(env, obj, "files", files);

    napi_value trackers;
    napi_create_array(env, &trackers);
    for (size_t i = 0; i < m.trackers.size(); ++i) {
        napi_set_element(env, trackers, static_cast<uint32_t>(i), MakeString(env, m.trackers[i]));
    }
    napi_set_named_property(env, obj, "trackers", trackers);

    napi_value isPrivate;
    napi_get_boolean(env, m.isPrivate, &isPrivate);
    napi_set_named_property(env, obj, "isPrivate", isPrivate);

    return MakeOkResult(env, obj);
}

size_t AppendTorrentExports(napi_property_descriptor* desc, size_t used) {
    desc[used++] = {"parseTorrentFile", nullptr, ParseTorrentFile, nullptr, nullptr, nullptr,
                    static_cast<napi_property_attributes>(napi_default), nullptr};
    return used;
}

} // namespace ark