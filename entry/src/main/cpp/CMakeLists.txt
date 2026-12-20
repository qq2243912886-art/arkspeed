# ArkSpeed 原生内核构建脚本（DevEco CAPI 工具链）
# host 测试目标 arktspeed_test 仅链接 core/ 纯函数（无 NAPI / OpenHarmony 依赖），
# 可在任意标准 C++17 环境编译执行（g++ / clang++ / MSVC）。
cmake_minimum_required(VERSION 3.12)
project(arktspeed)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

# —— 设备侧 NAPI 共享库（DevEco 构建时编译）——
add_library(arktspeed SHARED
  arktspeed_module.cpp
  napi/napi_url_parse.cpp
  napi/napi_sha1.cpp
  napi/napi_md4_ed2k.cpp
  napi/napi_bencode.cpp
  napi/napi_torrent.cpp
  napi/napi_tracker.cpp
  napi/napi_peer_wire.cpp
  core/url_parse.cpp
  core/sha1.cpp
  core/md4.cpp
  core/ed2k_hash.cpp
  core/bencode.cpp
  core/torrent_meta.cpp
  core/tracker_resp.cpp
  core/peer_wire.cpp
)

target_include_directories(arktspeed PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})
target_link_libraries(arktspeed PUBLIC libace_napi.z.so)

# —— host 纯函数单测（无 OH 依赖；仅 host 构建，避免被 HAP/NAPI 交叉编译带上）——
if(NOT OHOS)
  add_executable(arktspeed_test
    test/test_main.cpp
    test/test_sha1_md4.cpp
    test/test_bencode.cpp
    test/test_url.cpp
    test/test_peer_wire.cpp
    core/url_parse.cpp
    core/sha1.cpp
    core/md4.cpp
    core/ed2k_hash.cpp
    core/bencode.cpp
    core/torrent_meta.cpp
    core/tracker_resp.cpp
    core/peer_wire.cpp
  )

  target_include_directories(arktspeed_test PRIVATE ${CMAKE_CURRENT_SOURCE_DIR})
endif()