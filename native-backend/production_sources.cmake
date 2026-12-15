# Shared production adapters: HAP and host integration tests compile the same files.
function(aquascope_production_sources output)
  set(base "${CMAKE_CURRENT_FUNCTION_LIST_DIR}/src")
  set(files
    net/upstream.cpp net/stream.cpp
    codec/compression.cpp codec/text_preview.cpp codec/crypto_body.cpp
    common/environment.cpp common/match.cpp
    interceptors/hosts.cpp interceptors/map.cpp interceptors/rewrite.cpp
    interceptors/block.cpp interceptors/breakpoint.cpp
    interceptors/surge.cpp
    interceptors/network_condition.cpp interceptors/report.cpp
    runtime/rule_engine.cpp runtime/protocol.cpp runtime/native_backend.cpp runtime/editor.cpp runtime/certificate_editor.cpp runtime/history_editor.cpp
    runtime/app_services.cpp runtime/router.cpp runtime/capture_session.cpp
    runtime/write_coordinator.cpp
    interceptors/rule_crud.cpp
    tls/cert_authority.cpp tls/client_cert.cpp
    http2/frame.cpp http2/hpack.cpp http2/huffman.cpp http2/connection.cpp http2/translate.cpp
    streams/sha1.cpp streams/ws.cpp streams/sse.cpp streams/mqtt.cpp streams/recorder.cpp
    script/host.cpp tools/features.cpp tools/advanced.cpp tools/text_diff.cpp tools/tools.cpp
    tools/http_client.cpp tools/script_console.cpp tools/qr.cpp tools/json_tree.cpp
    mcp/surface.cpp mcp/rules.cpp mcp/http_server.cpp mcp/dispatcher.cpp
    query/search.cpp storage/transaction_store.cpp storage/config_store.cpp
    storage/rule_store.cpp storage/path_resolver.cpp storage/prefs_codec.cpp
    capture/materialize.cpp capture/favorites.cpp tools/replay.cpp
  )
  list(TRANSFORM files PREPEND "${base}/")
  set(${output} ${files} PARENT_SCOPE)
endfunction()

function(aquascope_link_codecs target)
  if(AQUASCOPE_CROSS_OHOS OR CMAKE_SYSTEM_NAME STREQUAL "OHOS")
    set(vendor "${CMAKE_CURRENT_FUNCTION_LIST_DIR}/../third_party")
    if(NOT TARGET aquascope_brotli)
      file(GLOB brotli_sources "${vendor}/brotli/c/common/*.c" "${vendor}/brotli/c/dec/*.c")
      add_library(aquascope_brotli STATIC ${brotli_sources})
      set_target_properties(aquascope_brotli PROPERTIES POSITION_INDEPENDENT_CODE ON)
      target_include_directories(aquascope_brotli PUBLIC "${vendor}/brotli/c/include")
    endif()
    if(NOT TARGET aquascope_zstd)
      file(GLOB zstd_sources "${vendor}/zstd/common/*.c" "${vendor}/zstd/compress/*.c" "${vendor}/zstd/decompress/*.c")
      add_library(aquascope_zstd STATIC ${zstd_sources})
      target_include_directories(aquascope_zstd PUBLIC "${vendor}/zstd" "${vendor}/zstd/common")
      target_compile_definitions(aquascope_zstd PRIVATE ZSTD_DISABLE_ASM)
    endif()
    target_include_directories(${target} PRIVATE "${vendor}/zstd")
    target_link_libraries(${target} PUBLIC z aquascope_zstd aquascope_brotli)
  else()
    find_package(ZLIB REQUIRED)
    find_path(NATIVE_ZSTD_INCLUDE zstd.h REQUIRED)
    find_library(NATIVE_ZSTD_LIBRARY NAMES zstd REQUIRED)
    find_path(NATIVE_BROTLI_INCLUDE brotli/decode.h REQUIRED)
    find_library(NATIVE_BROTLI_LIBRARY NAMES brotlidec REQUIRED)
    find_library(NATIVE_BROTLICOMMON_LIBRARY NAMES brotlicommon REQUIRED)
    target_include_directories(${target} PRIVATE ${NATIVE_ZSTD_INCLUDE} ${NATIVE_BROTLI_INCLUDE})
    target_link_libraries(${target} PUBLIC ZLIB::ZLIB ${NATIVE_ZSTD_LIBRARY} ${NATIVE_BROTLI_LIBRARY} ${NATIVE_BROTLICOMMON_LIBRARY})
  endif()
endfunction()
