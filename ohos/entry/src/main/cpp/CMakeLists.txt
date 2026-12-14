cmake_minimum_required(VERSION 3.16)
project(aquascope_native LANGUAGES C CXX)



set(BRIDGE_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../../../../../third_party/quickjs-c-bridge/cxx")
set(QUICKJS "${BRIDGE_ROOT}/quickjs")
file(STRINGS "${QUICKJS}/VERSION" QUICKJS_VERSION)
add_library(fastdev_quickjs_runtime SHARED
    "${QUICKJS}/cutils.c"
    "${QUICKJS}/libregexp.c"
    "${QUICKJS}/libunicode.c"
    "${QUICKJS}/quickjs.c"
    "${BRIDGE_ROOT}/libfastdev_quickjs_runtime.cpp")
target_compile_features(fastdev_quickjs_runtime PRIVATE cxx_std_17)
target_compile_definitions(fastdev_quickjs_runtime PRIVATE CONFIG_VERSION="${QUICKJS_VERSION}" _GNU_SOURCE AQUASCOPE_OHOS)
target_link_libraries(fastdev_quickjs_runtime PRIVATE m)
set_target_properties(fastdev_quickjs_runtime PROPERTIES CXX_VISIBILITY_PRESET hidden)

set(ZSTD_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/../../../../../third_party/zstd")
file(GLOB ZSTD_SOURCES CONFIGURE_DEPENDS
    "${ZSTD_ROOT}/common/*.c"
    "${ZSTD_ROOT}/compress/*.c"
    "${ZSTD_ROOT}/decompress/*.c")
add_library(aquascope_zstd SHARED ${ZSTD_SOURCES})
target_include_directories(aquascope_zstd PRIVATE "${ZSTD_ROOT}" "${ZSTD_ROOT}/common")
target_compile_definitions(aquascope_zstd PRIVATE ZSTD_DISABLE_ASM)
set(AQUASCOPE_NATIVE "${CMAKE_CURRENT_SOURCE_DIR}/../../../../../native-backend")
set(AQUASCOPE_CORE_SOURCES
    "${AQUASCOPE_NATIVE}/src/storage/json_value.cpp"
    "${AQUASCOPE_NATIVE}/src/storage/sha256.cpp"
    "${AQUASCOPE_NATIVE}/src/storage/atomic_file.cpp"
    "${AQUASCOPE_NATIVE}/src/binding/event_bridge.cpp"
    "${AQUASCOPE_NATIVE}/src/net/listener.cpp"
    "${AQUASCOPE_NATIVE}/src/interceptors/chain.cpp"
    "${AQUASCOPE_NATIVE}/src/http1/parser.cpp"
    "${AQUASCOPE_NATIVE}/src/capture/body_store.cpp"
    "${AQUASCOPE_NATIVE}/src/capture/favorites.cpp"
    "${AQUASCOPE_NATIVE}/src/capture/materialize.cpp"
    "${AQUASCOPE_NATIVE}/src/query/capture_index.cpp"
    "${AQUASCOPE_NATIVE}/src/export/exporter.cpp"
    "${AQUASCOPE_NATIVE}/src/export/redaction.cpp"
    "${AQUASCOPE_NATIVE}/src/export/zip.cpp"
    "${AQUASCOPE_NATIVE}/src/export/job.cpp"
    "${AQUASCOPE_NATIVE}/src/export/zip_export.cpp"
    "${AQUASCOPE_NATIVE}/src/tools/tools.cpp"
    "${AQUASCOPE_NATIVE}/src/runtime/router.cpp"
    "${AQUASCOPE_NATIVE}/src/runtime/app_services.cpp"
    "${AQUASCOPE_NATIVE}/src/runtime/capture_session.cpp"
    "${AQUASCOPE_NATIVE}/src/http1/transaction.cpp"
    "${AQUASCOPE_NATIVE}/src/tools/replay.cpp")

include("${AQUASCOPE_NATIVE}/production_sources.cmake")
aquascope_production_sources(PRODUCTION_SOURCES)
list(APPEND AQUASCOPE_CORE_SOURCES ${PRODUCTION_SOURCES})
list(REMOVE_DUPLICATES AQUASCOPE_CORE_SOURCES)
set(NATIVE_OPENSSL "${AQUASCOPE_NATIVE}/../build/openssl-src/openssl-openssl-3.0.15")
if(NOT EXISTS "${NATIVE_OPENSSL}/libssl.a" OR NOT EXISTS "${NATIVE_OPENSSL}/libcrypto.a")
  message(FATAL_ERROR "Build OHOS OpenSSL with tool/build_openssl_ohos.ps1 before HAP assembly")
endif()
add_library(aquascope_core SHARED napi_init.cpp ${AQUASCOPE_CORE_SOURCES})
aquascope_link_codecs(aquascope_core)
target_compile_features(aquascope_core PRIVATE cxx_std_17)
target_compile_definitions(aquascope_core PRIVATE AQUASCOPE_OHOS)
target_include_directories(aquascope_core PRIVATE
    "${AQUASCOPE_NATIVE}/include"
    "${AQUASCOPE_NATIVE}/src"
    "${AQUASCOPE_NATIVE}/src/storage"
    "${AQUASCOPE_NATIVE}/src/capture"
    "${AQUASCOPE_NATIVE}/src/query"
    "${AQUASCOPE_NATIVE}/src/export"
    "${AQUASCOPE_NATIVE}/src/runtime"
    "${AQUASCOPE_NATIVE}/src/http1"
    "${AQUASCOPE_NATIVE}/src/binding")
target_include_directories(aquascope_core PRIVATE "${NATIVE_OPENSSL}/include")
# QuickJS's VERSION text must not shadow libc++ <version> on Windows.
target_compile_options(aquascope_core PRIVATE "-iquote${QUICKJS}")
target_link_libraries(aquascope_core PUBLIC libace_napi.z.so fastdev_quickjs_runtime
    "${NATIVE_OPENSSL}/libssl.a" "${NATIVE_OPENSSL}/libcrypto.a")
set_target_properties(aquascope_core PROPERTIES CXX_VISIBILITY_PRESET hidden)
