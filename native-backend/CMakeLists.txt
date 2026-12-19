cmake_minimum_required(VERSION 3.20)
project(aquascope_core LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

option(AQUASCOPE_WITH_TLS "Build TLS support into the core" OFF)
option(AQUASCOPE_WITH_HTTP2 "Build HTTP/2 support into the core" OFF)
option(AQUASCOPE_WITH_SCRIPT "Build QuickJS host into the core" OFF)
option(AQUASCOPE_WITH_EXPORT "Build export pipeline into the core" OFF)
option(AQUASCOPE_WITH_MCP "Build MCP server into the core" OFF)
option(AQUASCOPE_BUILD_NAPI "Build the N-API binding target" OFF)
option(AQUASCOPE_CROSS_OHOS "Cross compile the core for OHOS" OFF)
option(AQUASCOPE_BUILD_QUICKJS "Build the QuickJS host library" OFF)
option(AQUASCOPE_SANITIZE "Build host tests with ASan/UBSan (GCC/Clang only)" OFF)
if(AQUASCOPE_SANITIZE)
  if(MSVC OR CMAKE_CXX_COMPILER_ID STREQUAL "MSVC")
    message(FATAL_ERROR "AQUASCOPE_SANITIZE requires GCC or Clang")
  endif()
  include(CheckCXXSourceCompiles)
  set(CMAKE_REQUIRED_FLAGS "-fsanitize=address,undefined")
  check_cxx_source_compiles("int main() { return 0; }" AQUASCOPE_HAVE_SANITIZER)
  unset(CMAKE_REQUIRED_FLAGS)
  if(NOT AQUASCOPE_HAVE_SANITIZER)
    message(FATAL_ERROR
      "AQUASCOPE_SANITIZE requested but the toolchain lacks ASan/UBSan runtime; "
      "install compiler-rt/libasan or use a toolchain that provides it")
  endif()
  add_compile_options(-fsanitize=address,undefined -fno-omit-frame-pointer)
  add_link_options(-fsanitize=address,undefined)
endif()
set(AQUASCOPE_NODE_API_INCLUDE_DIR "" CACHE PATH "Directory containing node_api.h")

add_library(aquascope_core STATIC
  src/core/core.cpp
  src/storage/json_value.cpp
  src/storage/sha256.cpp
  src/storage/atomic_file.cpp
  src/storage/transaction_store.cpp
  src/storage/path_resolver.cpp
  src/storage/prefs_codec.cpp
  src/storage/config_store.cpp
  src/storage/rule_store.cpp
  src/runtime/runtime_state.cpp
  src/runtime/write_coordinator.cpp
  src/net/listener.cpp
  src/http1/parser.cpp
  src/http1/relay.cpp
  src/http1/transaction.cpp
  src/common/match.cpp
  src/common/environment.cpp
  src/interceptors/chain.cpp
  src/interceptors/hosts.cpp
  src/interceptors/block.cpp
  src/interceptors/map.cpp
  src/interceptors/rewrite.cpp
  src/capture/body_store.cpp
  src/query/capture_index.cpp
  src/export/exporter.cpp
  src/export/redaction.cpp
  src/export/zip.cpp
  src/export/job.cpp
  src/export/zip_export.cpp
  src/binding/async_job.cpp
  src/binding/event_bridge.cpp
  src/binding/environment_lifetime.cpp
)

target_include_directories(aquascope_core PUBLIC ${CMAKE_CURRENT_SOURCE_DIR}/include)
target_include_directories(aquascope_core PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/src ${CMAKE_CURRENT_SOURCE_DIR}/src/binding)
include(${CMAKE_CURRENT_SOURCE_DIR}/production_sources.cmake)
aquascope_production_sources(PRODUCTION_SOURCES)
aquascope_link_codecs(aquascope_core)
get_target_property(CORE_SOURCES aquascope_core SOURCES)
list(APPEND CORE_SOURCES ${PRODUCTION_SOURCES})
list(REMOVE_DUPLICATES CORE_SOURCES)
set_property(TARGET aquascope_core PROPERTY SOURCES ${CORE_SOURCES})
set(RUNTIME_QUICKJS_DIR ${CMAKE_CURRENT_SOURCE_DIR}/../third_party/quickjs-c-bridge/cxx/quickjs)
file(STRINGS ${RUNTIME_QUICKJS_DIR}/VERSION RUNTIME_QUICKJS_VERSION LIMIT_COUNT 1)
add_library(aquascope_runtime_js STATIC
  ${RUNTIME_QUICKJS_DIR}/quickjs.c ${RUNTIME_QUICKJS_DIR}/cutils.c
  ${RUNTIME_QUICKJS_DIR}/libregexp.c ${RUNTIME_QUICKJS_DIR}/libunicode.c
  ${RUNTIME_QUICKJS_DIR}/libbf.c)
target_compile_definitions(aquascope_runtime_js PRIVATE CONFIG_VERSION="${RUNTIME_QUICKJS_VERSION}")
target_compile_options(aquascope_core PRIVATE "-iquote${RUNTIME_QUICKJS_DIR}")
target_link_libraries(aquascope_core PUBLIC aquascope_runtime_js)
if(AQUASCOPE_CROSS_OHOS)
  set(NATIVE_OPENSSL ${CMAKE_CURRENT_SOURCE_DIR}/../build/openssl-src/openssl-openssl-3.0.15)
  target_include_directories(aquascope_core PRIVATE ${NATIVE_OPENSSL}/include)
  target_link_libraries(aquascope_core PUBLIC ${NATIVE_OPENSSL}/libssl.a ${NATIVE_OPENSSL}/libcrypto.a)
else()
  find_package(OpenSSL REQUIRED)
  target_link_libraries(aquascope_core PUBLIC OpenSSL::SSL OpenSSL::Crypto)
endif()
target_compile_definitions(aquascope_core PUBLIC AQUASCOPE_PLATFORM_HOST=1)

if(AQUASCOPE_CROSS_OHOS)
  target_compile_definitions(aquascope_core PUBLIC AQUASCOPE_PLATFORM_OHOS=1)
  target_link_libraries(aquascope_core PUBLIC pthread)
else()
find_package(Threads REQUIRED)
target_link_libraries(aquascope_core PUBLIC Threads::Threads)

if(WIN32)
  target_link_libraries(aquascope_core PUBLIC ws2_32 winmm)
endif()
endif()

if(AQUASCOPE_WITH_TLS)
  target_compile_definitions(aquascope_core PUBLIC AQUASCOPE_WITH_TLS=1)
endif()
if(AQUASCOPE_WITH_HTTP2)
  target_compile_definitions(aquascope_core PUBLIC AQUASCOPE_WITH_HTTP2=1)
endif()
if(AQUASCOPE_WITH_SCRIPT)
  target_compile_definitions(aquascope_core PUBLIC AQUASCOPE_WITH_SCRIPT=1)
endif()
if(AQUASCOPE_WITH_EXPORT)
  target_compile_definitions(aquascope_core PUBLIC AQUASCOPE_WITH_EXPORT=1)
endif()
if(AQUASCOPE_WITH_MCP)
  target_compile_definitions(aquascope_core PUBLIC AQUASCOPE_WITH_MCP=1)
endif()

if(MSVC)
  target_compile_options(aquascope_core PRIVATE /W4)
else()
  target_compile_options(aquascope_core PRIVATE -Wall -Wextra -Wpedantic)
endif()

if(AQUASCOPE_BUILD_NAPI)
  if(NOT AQUASCOPE_NODE_API_INCLUDE_DIR)
    message(FATAL_ERROR "AQUASCOPE_BUILD_NAPI requires AQUASCOPE_NODE_API_INCLUDE_DIR")
  endif()
  add_library(aquascope_napi MODULE src/binding/napi_binding.cpp)
  target_include_directories(aquascope_napi PRIVATE ${AQUASCOPE_NODE_API_INCLUDE_DIR})
  target_link_libraries(aquascope_napi PRIVATE aquascope_core)
endif()

if(AQUASCOPE_BUILD_QUICKJS)
  set(QUICKJS_HOST_DIR ${CMAKE_CURRENT_SOURCE_DIR}/../third_party/quickjs-c-bridge/cxx/quickjs)
  if(NOT EXISTS ${QUICKJS_HOST_DIR}/quickjs.c)
    message(FATAL_ERROR "QuickJS sources not found at ${QUICKJS_HOST_DIR}")
  endif()
  file(STRINGS ${QUICKJS_HOST_DIR}/VERSION QUICKJS_HOST_VERSION LIMIT_COUNT 1)
  add_library(aquascope_quickjs STATIC
    ${QUICKJS_HOST_DIR}/quickjs.c
    ${QUICKJS_HOST_DIR}/cutils.c
    ${QUICKJS_HOST_DIR}/libregexp.c
    ${QUICKJS_HOST_DIR}/libunicode.c
    ${QUICKJS_HOST_DIR}/libbf.c
  )
  target_include_directories(aquascope_quickjs PUBLIC ${QUICKJS_HOST_DIR})
  target_compile_definitions(aquascope_quickjs PRIVATE CONFIG_VERSION="${QUICKJS_HOST_VERSION}")
endif()

include(CTest)

if(BUILD_TESTING AND NOT AQUASCOPE_CROSS_OHOS)
  add_executable(aquascope_test_native_backend tests/test_native_backend.cpp)
  target_link_libraries(aquascope_test_native_backend PRIVATE aquascope_core)
  target_include_directories(aquascope_test_native_backend PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/src)
  add_test(NAME PRODUCTION.integration COMMAND aquascope_test_native_backend)
  add_executable(aquascope_test_certificate_editor tests/test_certificate_editor.cpp)
  target_link_libraries(aquascope_test_certificate_editor PRIVATE aquascope_core)
  target_include_directories(aquascope_test_certificate_editor PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/src)
  add_test(NAME PRODUCTION.certificates COMMAND aquascope_test_certificate_editor)
  add_executable(aquascope_test_history_editor tests/test_history_editor.cpp)
  target_link_libraries(aquascope_test_history_editor PRIVATE aquascope_core)
  target_include_directories(aquascope_test_history_editor PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/src)
  add_test(NAME PRODUCTION.history COMMAND aquascope_test_history_editor)
  add_executable(aquascope_test_settings_editor tests/test_settings_editor.cpp)
  target_link_libraries(aquascope_test_settings_editor PRIVATE aquascope_core)
  target_include_directories(aquascope_test_settings_editor PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/src)
  add_test(NAME PRODUCTION.settings COMMAND aquascope_test_settings_editor)
  set_tests_properties(PRODUCTION.integration PROPERTIES TIMEOUT 90)
  add_executable(aquascope_test_production_protocol tests/test_production_protocol.cpp)
  target_link_libraries(aquascope_test_production_protocol PRIVATE aquascope_core)
  target_include_directories(aquascope_test_production_protocol PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/src)
  add_test(NAME PRODUCTION.protocol COMMAND aquascope_test_production_protocol)
  set_tests_properties(PRODUCTION.protocol PROPERTIES TIMEOUT 60)
  find_package(Python3 REQUIRED COMPONENTS Interpreter)
  add_test(NAME CONTRACT.native COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/test_contract_extract.py)
  add_test(NAME STORAGE.contract COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/test_storage_inventory.py)
  add_test(NAME FIXTURE.compat COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/tests/test_compat_fixtures.py)
  add_test(NAME ABI.retirement COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/../test/test_core_abi_retirement.py)
  add_test(NAME NATIVE.dependencies COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/../test/test_native_only.py)
  add_test(NAME MIHOMO.entry COMMAND ${Python3_EXECUTABLE} ${CMAKE_CURRENT_SOURCE_DIR}/../test/test_mihomo_entry.py)
endif()

if(BUILD_TESTING)
  add_executable(aquascope_shadow_dump tools/shadow_dump.cpp)
  target_link_libraries(aquascope_shadow_dump PRIVATE aquascope_core)
  target_include_directories(aquascope_shadow_dump PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/src/storage)
  # Host harness for the production backend; the ArkTS VPN tunnel drives it
  # exactly like the on-device proxy during host integration checks.
  add_executable(aquascope_proxy_host tools/proxy_host.cpp)
  target_link_libraries(aquascope_proxy_host PRIVATE aquascope_core)
  target_include_directories(aquascope_proxy_host PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/src)
endif()

if(BUILD_TESTING AND NOT AQUASCOPE_CROSS_OHOS)
  add_executable(aquascope_test_abi tests/test_abi.cpp)
  target_link_libraries(aquascope_test_abi PRIVATE aquascope_core)
  add_test(NAME ABI.contract COMMAND aquascope_test_abi)

  add_executable(aquascope_test_paths tests/test_path_resolver.cpp)
  target_link_libraries(aquascope_test_paths PRIVATE aquascope_core)
  add_test(NAME PATH.resolver COMMAND aquascope_test_paths)

  add_executable(aquascope_test_prefs tests/test_prefs_codec.cpp)
  target_link_libraries(aquascope_test_prefs PRIVATE aquascope_core)
  target_compile_definitions(aquascope_test_prefs PRIVATE
    AQUASCOPE_SOURCE_DIR="${CMAKE_CURRENT_SOURCE_DIR}/..")
  add_test(NAME PREFS.codec COMMAND aquascope_test_prefs)

  add_executable(aquascope_test_config tests/test_config_store.cpp)
  target_link_libraries(aquascope_test_config PRIVATE aquascope_core)
  target_include_directories(aquascope_test_config PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/src/storage)
  target_compile_definitions(aquascope_test_config PRIVATE
    AQUASCOPE_SOURCE_DIR="${CMAKE_CURRENT_SOURCE_DIR}/..")
  add_test(NAME CONFIG.store COMMAND aquascope_test_config)

  add_executable(aquascope_test_rules tests/test_rule_store.cpp)
  target_link_libraries(aquascope_test_rules PRIVATE aquascope_core)
  target_include_directories(aquascope_test_rules PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/src/storage)
  target_compile_definitions(aquascope_test_rules PRIVATE
    AQUASCOPE_SOURCE_DIR="${CMAKE_CURRENT_SOURCE_DIR}/..")
  add_test(NAME RULE.store COMMAND aquascope_test_rules)

  add_executable(aquascope_test_transaction tests/test_transaction.cpp)
  target_link_libraries(aquascope_test_transaction PRIVATE aquascope_core)
  target_include_directories(aquascope_test_transaction PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/src/storage)
  add_test(NAME TX.store COMMAND aquascope_test_transaction)

  add_executable(aquascope_test_atomic_replace tests/test_atomic_replace.cpp)
  target_link_libraries(aquascope_test_atomic_replace PRIVATE aquascope_core)
  target_include_directories(aquascope_test_atomic_replace PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/src/storage)
  add_test(NAME STORAGE.atomic_replace COMMAND aquascope_test_atomic_replace)

  add_executable(aquascope_test_surge tests/test_surge.cpp)
  target_link_libraries(aquascope_test_surge PRIVATE aquascope_core)
  target_include_directories(aquascope_test_surge PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src
    ${CMAKE_CURRENT_SOURCE_DIR}/src/interceptors
    ${CMAKE_CURRENT_SOURCE_DIR}/src/script
    ${CMAKE_CURRENT_SOURCE_DIR}/src/storage
    ${CMAKE_CURRENT_SOURCE_DIR}/src/mcp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/runtime)
  add_test(NAME SURGE.rules COMMAND aquascope_test_surge)

  add_executable(aquascope_test_history tests/test_history.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/capture/materialize.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/storage/json_value.cpp)
  target_include_directories(aquascope_test_history PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src/capture
    ${CMAKE_CURRENT_SOURCE_DIR}/src/storage)
  target_compile_definitions(aquascope_test_history PRIVATE
    AQUASCOPE_SOURCE_DIR="${CMAKE_CURRENT_SOURCE_DIR}/..")
  add_test(NAME HISTORY.core COMMAND aquascope_test_history)

  add_executable(aquascope_test_favorites tests/test_favorites.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/capture/favorites.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/storage/json_value.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/storage/atomic_file.cpp)
  target_include_directories(aquascope_test_favorites PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src/capture
    ${CMAKE_CURRENT_SOURCE_DIR}/src/storage)
  add_test(NAME FAVORITE.core COMMAND aquascope_test_favorites)

  add_executable(aquascope_test_search tests/test_search.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/query/search.cpp)
  target_include_directories(aquascope_test_search PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src/query
    ${CMAKE_CURRENT_SOURCE_DIR}/src/http1)
  add_test(NAME SEARCH.core COMMAND aquascope_test_search)

  add_executable(aquascope_test_export_service tests/test_export_service.cpp)
  target_link_libraries(aquascope_test_export_service PRIVATE aquascope_core)
  target_include_directories(aquascope_test_export_service PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src/export
    ${CMAKE_CURRENT_SOURCE_DIR}/src/capture
    ${CMAKE_CURRENT_SOURCE_DIR}/src/query
    ${CMAKE_CURRENT_SOURCE_DIR}/src/storage)
  add_test(NAME EXPORT.service COMMAND aquascope_test_export_service)

  add_executable(aquascope_test_tools tests/test_tools.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/tools/tools.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/storage/json_value.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/storage/sha256.cpp)
  target_include_directories(aquascope_test_tools PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src/tools
    ${CMAKE_CURRENT_SOURCE_DIR}/src/storage)
  target_compile_definitions(aquascope_test_tools PRIVATE
    AQUASCOPE_SOURCE_DIR="${CMAKE_CURRENT_SOURCE_DIR}/..")
  add_test(NAME TOOL.core COMMAND aquascope_test_tools)

  add_executable(aquascope_test_features tests/test_features.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/tools/features.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/tools/tools.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/storage/json_value.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/storage/sha256.cpp)
  target_include_directories(aquascope_test_features PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src/tools
    ${CMAKE_CURRENT_SOURCE_DIR}/src/storage)
  add_test(NAME FEATURE.core COMMAND aquascope_test_features)

  add_executable(aquascope_test_mcp tests/test_mcp.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/mcp/surface.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/storage/json_value.cpp)
  target_include_directories(aquascope_test_mcp PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src/mcp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/runtime
    ${CMAKE_CURRENT_SOURCE_DIR}/src/storage)
  add_test(NAME MCP.core COMMAND aquascope_test_mcp)

  add_executable(aquascope_test_mcp_tools tests/test_mcp_tools.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/mcp/dispatcher.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/mcp/rules.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/mcp/surface.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/capture/favorites.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/runtime/app_services.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/export/exporter.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/tools/tools.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/tools/advanced.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/query/search.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/capture/materialize.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/tools/replay.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/tools/http_client.cpp)
  target_link_libraries(aquascope_test_mcp_tools PRIVATE aquascope_core
    OpenSSL::SSL OpenSSL::Crypto)
  target_include_directories(aquascope_test_mcp_tools PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src/mcp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/runtime
    ${CMAKE_CURRENT_SOURCE_DIR}/src/query
    ${CMAKE_CURRENT_SOURCE_DIR}/src/capture
    ${CMAKE_CURRENT_SOURCE_DIR}/src/tools
    ${CMAKE_CURRENT_SOURCE_DIR}/src/storage
    ${CMAKE_CURRENT_SOURCE_DIR}/src/http1)
  if(WIN32)
    target_link_libraries(aquascope_test_mcp_tools PRIVATE ws2_32)
  endif()
  add_test(NAME MCP.tools COMMAND aquascope_test_mcp_tools)

  add_executable(aquascope_test_mcp_http tests/test_mcp_http.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/mcp/http_server.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/mcp/surface.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/mcp/dispatcher.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/mcp/rules.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/mcp/surface.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/capture/favorites.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/runtime/app_services.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/export/exporter.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/tools/tools.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/tools/advanced.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/query/search.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/capture/materialize.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/tools/replay.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/tools/http_client.cpp)
  target_link_libraries(aquascope_test_mcp_http PRIVATE aquascope_core
    OpenSSL::SSL OpenSSL::Crypto)
  target_include_directories(aquascope_test_mcp_http PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src/mcp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/runtime
    ${CMAKE_CURRENT_SOURCE_DIR}/src/query
    ${CMAKE_CURRENT_SOURCE_DIR}/src/capture
    ${CMAKE_CURRENT_SOURCE_DIR}/src/tools
    ${CMAKE_CURRENT_SOURCE_DIR}/src/storage
    ${CMAKE_CURRENT_SOURCE_DIR}/src/http1)
  if(WIN32)
    target_link_libraries(aquascope_test_mcp_http PRIVATE ws2_32)
  endif()
  add_test(NAME MCP.http COMMAND aquascope_test_mcp_http)

  add_executable(aquascope_test_router tests/test_router.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/runtime/router.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/storage/json_value.cpp)
  target_include_directories(aquascope_test_router PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src/runtime
    ${CMAKE_CURRENT_SOURCE_DIR}/src/storage)
  add_test(NAME ROUTER.core COMMAND aquascope_test_router)

  add_executable(aquascope_test_app_services tests/test_app_services.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/runtime/app_services.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/runtime/router.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/export/exporter.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/capture/materialize.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/tools/tools.cpp)
  target_link_libraries(aquascope_test_app_services PRIVATE aquascope_core)
  target_include_directories(aquascope_test_app_services PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src/runtime
    ${CMAKE_CURRENT_SOURCE_DIR}/src/query
    ${CMAKE_CURRENT_SOURCE_DIR}/src/capture
    ${CMAKE_CURRENT_SOURCE_DIR}/src/export
    ${CMAKE_CURRENT_SOURCE_DIR}/src/tools
    ${CMAKE_CURRENT_SOURCE_DIR}/src/storage
    ${CMAKE_CURRENT_SOURCE_DIR}/src/http1)
  add_test(NAME UI.core COMMAND aquascope_test_app_services)
  add_executable(aquascope_test_takeover tests/test_takeover.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/runtime/core_runtime.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/capture/materialize.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/capture/favorites.cpp)
  target_link_libraries(aquascope_test_takeover PRIVATE aquascope_core)
  target_include_directories(aquascope_test_takeover PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src/runtime
    ${CMAKE_CURRENT_SOURCE_DIR}/src/capture
    ${CMAKE_CURRENT_SOURCE_DIR}/src/query
    ${CMAKE_CURRENT_SOURCE_DIR}/src/storage
    ${CMAKE_CURRENT_SOURCE_DIR}/src/net
    ${CMAKE_CURRENT_SOURCE_DIR}/src/http1)
  if(WIN32)
    target_link_libraries(aquascope_test_takeover PRIVATE ws2_32)
  endif()
  add_test(NAME TAKEOVER.core COMMAND aquascope_test_takeover)
  add_executable(aquascope_test_app_ports tests/test_app_ports.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/runtime/capture_session.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/runtime/app_services.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/runtime/router.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/export/exporter.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/capture/materialize.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/capture/favorites.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/tools/tools.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/tools/replay.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/tools/http_client.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/http1/transaction.cpp)
  target_link_libraries(aquascope_test_app_ports PRIVATE aquascope_core
    OpenSSL::SSL OpenSSL::Crypto)
  target_include_directories(aquascope_test_app_ports PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src
    ${CMAKE_CURRENT_SOURCE_DIR}/src/runtime
    ${CMAKE_CURRENT_SOURCE_DIR}/src/capture
    ${CMAKE_CURRENT_SOURCE_DIR}/src/query
    ${CMAKE_CURRENT_SOURCE_DIR}/src/export
    ${CMAKE_CURRENT_SOURCE_DIR}/src/tools
    ${CMAKE_CURRENT_SOURCE_DIR}/src/storage
    ${CMAKE_CURRENT_SOURCE_DIR}/src/http1
    ${CMAKE_CURRENT_SOURCE_DIR}/src/interceptors
    ${CMAKE_CURRENT_SOURCE_DIR}/src/net)
  if(WIN32)
    target_link_libraries(aquascope_test_app_ports PRIVATE ws2_32)
  endif()
  add_test(NAME PORT.core COMMAND aquascope_test_app_ports)



  add_executable(aquascope_test_remote tests/test_remote.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/remote/remote.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/tools/http_client.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/storage/json_value.cpp)
  target_link_libraries(aquascope_test_remote PRIVATE aquascope_core
    OpenSSL::SSL OpenSSL::Crypto)
  target_include_directories(aquascope_test_remote PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src/remote
    ${CMAKE_CURRENT_SOURCE_DIR}/src/runtime
    ${CMAKE_CURRENT_SOURCE_DIR}/src/interceptors
    ${CMAKE_CURRENT_SOURCE_DIR}/src/tools
    ${CMAKE_CURRENT_SOURCE_DIR}/src/storage
    ${CMAKE_CURRENT_SOURCE_DIR}/src/http1)
  if(WIN32)
    target_link_libraries(aquascope_test_remote PRIVATE ws2_32)
  endif()
  add_test(NAME REMOTE.core COMMAND aquascope_test_remote)
  add_executable(aquascope_test_qr tests/test_qr.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/tools/qr.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/storage/json_value.cpp)
  target_include_directories(aquascope_test_qr PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src/tools
    ${CMAKE_CURRENT_SOURCE_DIR}/src/storage)
  target_compile_definitions(aquascope_test_qr PRIVATE
    AQUASCOPE_SOURCE_DIR="${CMAKE_CURRENT_SOURCE_DIR}/..")
  add_test(NAME ADV.qr COMMAND aquascope_test_qr)
  set(PERF_QUICKJS "${CMAKE_CURRENT_SOURCE_DIR}/../third_party/quickjs-c-bridge/cxx/quickjs")
  file(STRINGS "${PERF_QUICKJS}/VERSION" PERF_QUICKJS_VERSION LIMIT_COUNT 1)
  add_executable(aquascope_test_perf_p5 tests/test_perf_p5.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/streams/ws.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/streams/sha1.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/tools/tools.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/runtime/router.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/interceptors/network_condition.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/query/search.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/script/host.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/storage/atomic_file.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/capture/materialize.cpp
    ${PERF_QUICKJS}/quickjs.c
    ${PERF_QUICKJS}/cutils.c
    ${PERF_QUICKJS}/libregexp.c
    ${PERF_QUICKJS}/libunicode.c
    ${PERF_QUICKJS}/libbf.c)
  target_link_libraries(aquascope_test_perf_p5 PRIVATE aquascope_core OpenSSL::Crypto)
  target_compile_definitions(aquascope_test_perf_p5 PRIVATE CONFIG_VERSION="${PERF_QUICKJS_VERSION}")
  target_include_directories(aquascope_test_perf_p5 PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src
    ${CMAKE_CURRENT_SOURCE_DIR}/src/net
    ${CMAKE_CURRENT_SOURCE_DIR}/src/query
    ${CMAKE_CURRENT_SOURCE_DIR}/src/capture
    ${CMAKE_CURRENT_SOURCE_DIR}/src/runtime
    ${CMAKE_CURRENT_SOURCE_DIR}/src/tools
    ${CMAKE_CURRENT_SOURCE_DIR}/src/streams
    ${CMAKE_CURRENT_SOURCE_DIR}/src/script
    ${CMAKE_CURRENT_SOURCE_DIR}/src/storage
    ${CMAKE_CURRENT_SOURCE_DIR}/src/http1
    ${PERF_QUICKJS})
  if(WIN32)
    target_link_libraries(aquascope_test_perf_p5 PRIVATE ws2_32)
  endif()
  add_test(NAME PERF.p5 COMMAND aquascope_test_perf_p5)



  add_executable(aquascope_test_lease tests/test_write_coordinator.cpp)
  target_link_libraries(aquascope_test_lease PRIVATE aquascope_core)
  target_include_directories(aquascope_test_lease PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src/runtime
    ${CMAKE_CURRENT_SOURCE_DIR}/src/storage)
  add_test(NAME LEASE.coordinator COMMAND aquascope_test_lease)

  add_executable(aquascope_test_net tests/test_net.cpp)
  target_link_libraries(aquascope_test_net PRIVATE aquascope_core)
  target_include_directories(aquascope_test_net PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src/net
    ${CMAKE_CURRENT_SOURCE_DIR}/src/runtime)
  add_test(NAME NET.listener COMMAND aquascope_test_net)

  add_executable(aquascope_test_http1 tests/test_http1.cpp)
  target_link_libraries(aquascope_test_http1 PRIVATE aquascope_core)
  target_include_directories(aquascope_test_http1 PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/src/http1)
  add_test(NAME HTTP1.parser COMMAND aquascope_test_http1)

  add_executable(aquascope_test_http2 tests/test_http2.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/http2/frame.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/http2/hpack.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/http2/huffman.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/http2/connection.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/http2/translate.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/http1/parser.cpp)
  target_include_directories(aquascope_test_http2 PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src/http2
    ${CMAKE_CURRENT_SOURCE_DIR}/src/http1)
  add_test(NAME HTTP2.core COMMAND aquascope_test_http2)

  add_executable(aquascope_test_streams tests/test_streams.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/streams/sha1.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/streams/ws.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/streams/sse.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/streams/mqtt.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/streams/recorder.cpp)
  target_include_directories(aquascope_test_streams PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src/streams
    ${CMAKE_CURRENT_SOURCE_DIR}/src/http1)
  add_test(NAME STREAMS.core COMMAND aquascope_test_streams)

  add_executable(aquascope_test_upstream tests/test_upstream.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/net/upstream.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/common/match.cpp)
  target_include_directories(aquascope_test_upstream PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src/net
    ${CMAKE_CURRENT_SOURCE_DIR}/src/common)
  if(WIN32)
    target_link_libraries(aquascope_test_upstream PRIVATE ws2_32)
  endif()
  add_test(NAME UPSTREAM.core COMMAND aquascope_test_upstream)

  add_executable(aquascope_test_relay tests/test_relay.cpp)
  target_link_libraries(aquascope_test_relay PRIVATE aquascope_core)
  target_include_directories(aquascope_test_relay PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src/http1
    ${CMAKE_CURRENT_SOURCE_DIR}/src/net)
  add_test(NAME HTTP1.relay COMMAND aquascope_test_relay)

  add_executable(aquascope_test_capture tests/test_capture.cpp)
  target_link_libraries(aquascope_test_capture PRIVATE aquascope_core)
  target_include_directories(aquascope_test_capture PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src/capture
    ${CMAKE_CURRENT_SOURCE_DIR}/src/storage)
  add_test(NAME CAPTURE.body COMMAND aquascope_test_capture)

  add_executable(aquascope_test_query tests/test_query.cpp)
  target_link_libraries(aquascope_test_query PRIVATE aquascope_core)
  target_include_directories(aquascope_test_query PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src/query
    ${CMAKE_CURRENT_SOURCE_DIR}/src/capture
    ${CMAKE_CURRENT_SOURCE_DIR}/src/binding
    ${CMAKE_CURRENT_SOURCE_DIR}/src/storage)
  add_test(NAME QUERY.index COMMAND aquascope_test_query)

  add_executable(aquascope_test_export tests/test_export.cpp)
  target_link_libraries(aquascope_test_export PRIVATE aquascope_core)
  target_include_directories(aquascope_test_export PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src/export
    ${CMAKE_CURRENT_SOURCE_DIR}/src/query
    ${CMAKE_CURRENT_SOURCE_DIR}/src/capture
    ${CMAKE_CURRENT_SOURCE_DIR}/src/storage)
  add_test(NAME EXPORT.min COMMAND aquascope_test_export)

  add_executable(aquascope_test_perf tests/test_perf.cpp)
  target_link_libraries(aquascope_test_perf PRIVATE aquascope_core)
  target_include_directories(aquascope_test_perf PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src/net
    ${CMAKE_CURRENT_SOURCE_DIR}/src/http2
    ${CMAKE_CURRENT_SOURCE_DIR}/src/query
    ${CMAKE_CURRENT_SOURCE_DIR}/src/capture
    ${CMAKE_CURRENT_SOURCE_DIR}/src/binding
    ${CMAKE_CURRENT_SOURCE_DIR}/src/storage)
  add_test(NAME PERF.p2 COMMAND aquascope_test_perf)

  # Second performance suite: forwarding, decompression, history load, HAR
  # export and combined rule matching. Brotli encoding is only needed to build
  # the fixed decompression sample, so it is linked here and nowhere else.
  find_package(ZLIB REQUIRED)
  find_path(PERF3_ZSTD_INCLUDE zstd.h REQUIRED)
  find_path(PERF3_BROTLI_INCLUDE brotli/encode.h REQUIRED)
  find_library(PERF3_BROTLIENC_LIBRARY NAMES brotlienc REQUIRED)
  add_executable(aquascope_test_perf_p3 tests/test_perf_p3.cpp)
  target_link_libraries(aquascope_test_perf_p3 PRIVATE aquascope_core
    ZLIB::ZLIB ${PERF3_BROTLIENC_LIBRARY})
  target_include_directories(aquascope_test_perf_p3 PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src/net
    ${CMAKE_CURRENT_SOURCE_DIR}/src/http2
    ${CMAKE_CURRENT_SOURCE_DIR}/src/http1
    ${CMAKE_CURRENT_SOURCE_DIR}/src/query
    ${CMAKE_CURRENT_SOURCE_DIR}/src/capture
    ${CMAKE_CURRENT_SOURCE_DIR}/src/binding
    ${CMAKE_CURRENT_SOURCE_DIR}/src/storage
    ${CMAKE_CURRENT_SOURCE_DIR}/src/runtime
    ${CMAKE_CURRENT_SOURCE_DIR}/src/interceptors
    ${CMAKE_CURRENT_SOURCE_DIR}/src/export
    ${CMAKE_CURRENT_SOURCE_DIR}/src/codec
    ${CMAKE_CURRENT_SOURCE_DIR}/src/tools
    ${CMAKE_CURRENT_SOURCE_DIR}/src/script
    ${CMAKE_CURRENT_SOURCE_DIR}/src/common
    ${PERF3_ZSTD_INCLUDE}
    ${PERF3_BROTLI_INCLUDE})
  if(WIN32)
    target_link_libraries(aquascope_test_perf_p3 PRIVATE ws2_32 psapi)
  endif()
  add_test(NAME PERF.p3 COMMAND aquascope_test_perf_p3)

  # Surge module hot paths: 4096-rule mixed table load with four plugins,
  # near-end hits, full-scan misses and URL-REGEX matching. Report only;
  # the suite never fails on timing.
  add_executable(aquascope_test_perf_surge tests/test_perf_surge.cpp)
  target_link_libraries(aquascope_test_perf_surge PRIVATE aquascope_core)
  target_include_directories(aquascope_test_perf_surge PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src/interceptors
    ${CMAKE_CURRENT_SOURCE_DIR}/src/http1
    ${CMAKE_CURRENT_SOURCE_DIR}/src/net
    ${CMAKE_CURRENT_SOURCE_DIR}/src/storage)
  add_test(NAME PERF.surge COMMAND aquascope_test_perf_surge)

  add_executable(aquascope_test_async tests/test_async.cpp)
  target_link_libraries(aquascope_test_async PRIVATE aquascope_core)
  target_include_directories(aquascope_test_async PRIVATE ${CMAKE_CURRENT_SOURCE_DIR}/src/binding)
  add_test(NAME ASYNC.boundaries COMMAND aquascope_test_async)

  find_package(OpenSSL QUIET)
  if(OPENSSL_FOUND)
    add_executable(aquascope_test_tls tests/test_tls_probe.cpp)
    target_link_libraries(aquascope_test_tls PRIVATE OpenSSL::SSL OpenSSL::Crypto)
    if(WIN32)
      target_link_libraries(aquascope_test_tls PRIVATE ws2_32)
    endif()
    add_test(NAME DEP.TLS COMMAND aquascope_test_tls)

    add_executable(aquascope_test_tls_mitm tests/test_tls_mitm.cpp
      ${CMAKE_CURRENT_SOURCE_DIR}/src/tls/cert_authority.cpp
      ${CMAKE_CURRENT_SOURCE_DIR}/src/tls/mitm.cpp
      ${CMAKE_CURRENT_SOURCE_DIR}/src/http1/relay.cpp
      ${CMAKE_CURRENT_SOURCE_DIR}/src/http1/parser.cpp
      ${CMAKE_CURRENT_SOURCE_DIR}/src/storage/sha256.cpp
      ${CMAKE_CURRENT_SOURCE_DIR}/src/storage/atomic_file.cpp
    )
    target_include_directories(aquascope_test_tls_mitm PRIVATE
      ${CMAKE_CURRENT_SOURCE_DIR}/src/tls
      ${CMAKE_CURRENT_SOURCE_DIR}/src/http1
      ${CMAKE_CURRENT_SOURCE_DIR}/src/storage)
    target_link_libraries(aquascope_test_tls_mitm PRIVATE OpenSSL::SSL OpenSSL::Crypto)
    if(WIN32)
      target_link_libraries(aquascope_test_tls_mitm PRIVATE ws2_32)
    endif()
    add_test(NAME TLS.mitm COMMAND aquascope_test_tls_mitm)

    add_executable(aquascope_test_mtls tests/test_client_cert.cpp
      ${CMAKE_CURRENT_SOURCE_DIR}/src/tls/cert_authority.cpp
      ${CMAKE_CURRENT_SOURCE_DIR}/src/tls/client_cert.cpp
      ${CMAKE_CURRENT_SOURCE_DIR}/src/storage/sha256.cpp
      ${CMAKE_CURRENT_SOURCE_DIR}/src/storage/atomic_file.cpp
    )
    target_include_directories(aquascope_test_mtls PRIVATE
      ${CMAKE_CURRENT_SOURCE_DIR}/src/tls
      ${CMAKE_CURRENT_SOURCE_DIR}/src/storage)
    target_link_libraries(aquascope_test_mtls PRIVATE OpenSSL::SSL OpenSSL::Crypto)
    if(WIN32)
      target_link_libraries(aquascope_test_mtls PRIVATE ws2_32)
    endif()
    add_test(NAME MTLS.client COMMAND aquascope_test_mtls)

    add_executable(aquascope_test_interceptors_real tests/test_interceptors_real.cpp
      ${CMAKE_CURRENT_SOURCE_DIR}/src/interceptors/chain.cpp
      ${CMAKE_CURRENT_SOURCE_DIR}/src/interceptors/hosts.cpp
      ${CMAKE_CURRENT_SOURCE_DIR}/src/interceptors/block.cpp
      ${CMAKE_CURRENT_SOURCE_DIR}/src/interceptors/map.cpp
      ${CMAKE_CURRENT_SOURCE_DIR}/src/interceptors/rewrite.cpp
      ${CMAKE_CURRENT_SOURCE_DIR}/src/interceptors/breakpoint.cpp
      ${CMAKE_CURRENT_SOURCE_DIR}/src/interceptors/network_condition.cpp
      ${CMAKE_CURRENT_SOURCE_DIR}/src/interceptors/report.cpp
      ${CMAKE_CURRENT_SOURCE_DIR}/src/common/match.cpp
      ${CMAKE_CURRENT_SOURCE_DIR}/src/common/environment.cpp
      ${CMAKE_CURRENT_SOURCE_DIR}/src/codec/crypto_body.cpp
      ${CMAKE_CURRENT_SOURCE_DIR}/src/storage/json_value.cpp
      ${CMAKE_CURRENT_SOURCE_DIR}/src/http1/parser.cpp)
    target_include_directories(aquascope_test_interceptors_real PRIVATE
      ${CMAKE_CURRENT_SOURCE_DIR}/src/interceptors
      ${CMAKE_CURRENT_SOURCE_DIR}/src/common
      ${CMAKE_CURRENT_SOURCE_DIR}/src/codec
      ${CMAKE_CURRENT_SOURCE_DIR}/src/http1
      ${CMAKE_CURRENT_SOURCE_DIR}/src/storage)
    target_compile_definitions(aquascope_test_interceptors_real PRIVATE
      AQUASCOPE_SOURCE_DIR="${CMAKE_CURRENT_SOURCE_DIR}/..")
    target_link_libraries(aquascope_test_interceptors_real PRIVATE OpenSSL::Crypto)
    if(WIN32)
      target_link_libraries(aquascope_test_interceptors_real PRIVATE ws2_32)
    endif()
    add_test(NAME REAL.core COMMAND aquascope_test_interceptors_real)

    add_executable(aquascope_test_advanced tests/test_advanced.cpp
      ${CMAKE_CURRENT_SOURCE_DIR}/src/tools/advanced.cpp
      ${CMAKE_CURRENT_SOURCE_DIR}/src/tools/text_diff.cpp
      ${CMAKE_CURRENT_SOURCE_DIR}/src/storage/json_value.cpp)
    target_include_directories(aquascope_test_advanced PRIVATE
      ${CMAKE_CURRENT_SOURCE_DIR}/src/tools
      ${CMAKE_CURRENT_SOURCE_DIR}/src/storage)
    target_compile_definitions(aquascope_test_advanced PRIVATE
      AQUASCOPE_SOURCE_DIR="${CMAKE_CURRENT_SOURCE_DIR}/..")
    target_link_libraries(aquascope_test_advanced PRIVATE OpenSSL::Crypto)
    add_test(NAME ADV.core COMMAND aquascope_test_advanced)

    add_executable(aquascope_test_http_client tests/test_http_client.cpp
      ${CMAKE_CURRENT_SOURCE_DIR}/src/tools/http_client.cpp)
    target_link_libraries(aquascope_test_http_client PRIVATE aquascope_core
      OpenSSL::SSL OpenSSL::Crypto)
    target_include_directories(aquascope_test_http_client PRIVATE
      ${CMAKE_CURRENT_SOURCE_DIR}/src/tools
      ${CMAKE_CURRENT_SOURCE_DIR}/src/http1)
    if(WIN32)
      target_link_libraries(aquascope_test_http_client PRIVATE ws2_32)
    endif()
    add_test(NAME ADV.http COMMAND aquascope_test_http_client)

    add_executable(aquascope_test_replay tests/test_replay.cpp
      ${CMAKE_CURRENT_SOURCE_DIR}/src/tools/replay.cpp
      ${CMAKE_CURRENT_SOURCE_DIR}/src/tools/http_client.cpp)
    target_link_libraries(aquascope_test_replay PRIVATE aquascope_core
      OpenSSL::SSL OpenSSL::Crypto)
    target_include_directories(aquascope_test_replay PRIVATE
      ${CMAKE_CURRENT_SOURCE_DIR}/src/tools
      ${CMAKE_CURRENT_SOURCE_DIR}/src/http1)
    if(WIN32)
      target_link_libraries(aquascope_test_replay PRIVATE ws2_32)
    endif()
    add_test(NAME ADV.replay COMMAND aquascope_test_replay)

  else()
    message(STATUS "OpenSSL not found: DEP.TLS probe target skipped")
  endif()

  set(QUICKJS_DIR ${CMAKE_CURRENT_SOURCE_DIR}/../third_party/quickjs-c-bridge/cxx/quickjs)
  if(EXISTS ${QUICKJS_DIR}/quickjs.c)
    file(STRINGS ${QUICKJS_DIR}/VERSION QUICKJS_VERSION LIMIT_COUNT 1)
    add_executable(aquascope_test_quickjs
      tests/test_quickjs_probe.cpp
      ${QUICKJS_DIR}/quickjs.c
      ${QUICKJS_DIR}/cutils.c
      ${QUICKJS_DIR}/libregexp.c
      ${QUICKJS_DIR}/libunicode.c
      ${QUICKJS_DIR}/libbf.c
    )
    target_include_directories(aquascope_test_quickjs PRIVATE ${QUICKJS_DIR})
    target_compile_definitions(aquascope_test_quickjs PRIVATE CONFIG_VERSION="${QUICKJS_VERSION}")
    add_test(NAME DEP.QUICKJS COMMAND aquascope_test_quickjs)
  else()
    message(STATUS "QuickJS sources not found: DEP.QUICKJS probe target skipped")
  endif()

  find_package(ZLIB QUIET)
  find_path(ZSTD_INCLUDE_DIR zstd.h)
  find_library(ZSTD_LIBRARY NAMES zstd)
  find_path(BROTLI_INCLUDE_DIR brotli/decode.h)
  find_library(BROTLIDEC_LIBRARY NAMES brotlidec)
  find_library(BROTLIENC_LIBRARY NAMES brotlienc)
  find_library(BROTLICOMMON_LIBRARY NAMES brotlicommon)
  if(ZLIB_FOUND AND ZSTD_INCLUDE_DIR AND ZSTD_LIBRARY AND BROTLI_INCLUDE_DIR
     AND BROTLIDEC_LIBRARY AND BROTLIENC_LIBRARY AND BROTLICOMMON_LIBRARY)
    add_executable(aquascope_test_codec tests/test_codec_probe.cpp)
    target_include_directories(aquascope_test_codec PRIVATE ${ZSTD_INCLUDE_DIR} ${BROTLI_INCLUDE_DIR})
    target_link_libraries(aquascope_test_codec PRIVATE ZLIB::ZLIB ${ZSTD_LIBRARY}
      ${BROTLIDEC_LIBRARY} ${BROTLIENC_LIBRARY} ${BROTLICOMMON_LIBRARY})
    add_test(NAME DEP.CODEC COMMAND aquascope_test_codec)

    add_executable(aquascope_test_codec_core tests/test_codec.cpp
      ${CMAKE_CURRENT_SOURCE_DIR}/src/codec/compression.cpp
      ${CMAKE_CURRENT_SOURCE_DIR}/src/codec/text_preview.cpp)
    target_include_directories(aquascope_test_codec_core PRIVATE
      ${CMAKE_CURRENT_SOURCE_DIR}/src/codec
      ${ZSTD_INCLUDE_DIR}
      ${BROTLI_INCLUDE_DIR})
    target_link_libraries(aquascope_test_codec_core PRIVATE ZLIB::ZLIB
      ${ZSTD_LIBRARY} ${BROTLIDEC_LIBRARY} ${BROTLIENC_LIBRARY}
      ${BROTLICOMMON_LIBRARY})
    add_test(NAME CODEC.core COMMAND aquascope_test_codec_core)

  add_executable(aquascope_test_chain tests/test_chain.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/interceptors/chain.cpp)
  target_include_directories(aquascope_test_chain PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src/interceptors
    ${CMAKE_CURRENT_SOURCE_DIR}/src/http1)
  add_test(NAME CHAIN.core COMMAND aquascope_test_chain)

  add_executable(aquascope_test_match tests/test_match.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/common/match.cpp)
  target_include_directories(aquascope_test_match PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src/common)
  add_test(NAME MATCH.core COMMAND aquascope_test_match)

  add_executable(aquascope_test_crud tests/test_crud.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/interceptors/rule_crud.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/common/match.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/storage/json_value.cpp)
  target_include_directories(aquascope_test_crud PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src/interceptors
    ${CMAKE_CURRENT_SOURCE_DIR}/src/common
    ${CMAKE_CURRENT_SOURCE_DIR}/src/storage)
  add_test(NAME CRUD.core COMMAND aquascope_test_crud)

  add_executable(aquascope_test_breakpoint tests/test_breakpoint.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/interceptors/breakpoint.cpp)
  target_include_directories(aquascope_test_breakpoint PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src/interceptors
    ${CMAKE_CURRENT_SOURCE_DIR}/src/http1)
  add_test(NAME BREAKPOINT.core COMMAND aquascope_test_breakpoint)

  add_executable(aquascope_test_weak_report tests/test_weak_report.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/interceptors/network_condition.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/interceptors/report.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/common/match.cpp)
  target_include_directories(aquascope_test_weak_report PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src/interceptors
    ${CMAKE_CURRENT_SOURCE_DIR}/src/common)
  add_test(NAME WEAK.core COMMAND aquascope_test_weak_report)
  add_test(NAME REPORT.core COMMAND aquascope_test_weak_report)

  add_executable(aquascope_test_combo tests/test_combo.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/interceptors/chain.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/interceptors/breakpoint.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/interceptors/network_condition.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/interceptors/report.cpp
    ${CMAKE_CURRENT_SOURCE_DIR}/src/common/match.cpp)
  target_include_directories(aquascope_test_combo PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src/interceptors
    ${CMAKE_CURRENT_SOURCE_DIR}/src/common
    ${CMAKE_CURRENT_SOURCE_DIR}/src/http1)
  add_test(NAME COMBO.core COMMAND aquascope_test_combo)

  add_executable(aquascope_test_combo_real tests/test_combo_real.cpp)
  target_link_libraries(aquascope_test_combo_real PRIVATE aquascope_core)
  target_include_directories(aquascope_test_combo_real PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/src/interceptors
    ${CMAKE_CURRENT_SOURCE_DIR}/src/common
    ${CMAKE_CURRENT_SOURCE_DIR}/src/http1)
  add_test(NAME COMBO.real COMMAND aquascope_test_combo_real)

  if(OPENSSL_FOUND AND EXISTS ${QUICKJS_DIR}/quickjs.c)
    add_executable(aquascope_test_script tests/test_script.cpp
      ${CMAKE_CURRENT_SOURCE_DIR}/src/script/host.cpp
      ${CMAKE_CURRENT_SOURCE_DIR}/src/storage/atomic_file.cpp
      ${QUICKJS_DIR}/quickjs.c
      ${QUICKJS_DIR}/cutils.c
      ${QUICKJS_DIR}/libregexp.c
      ${QUICKJS_DIR}/libunicode.c
      ${QUICKJS_DIR}/libbf.c)
    target_include_directories(aquascope_test_script PRIVATE
      ${CMAKE_CURRENT_SOURCE_DIR}/src/script
      ${CMAKE_CURRENT_SOURCE_DIR}/src/storage
      ${QUICKJS_DIR})
    target_compile_definitions(aquascope_test_script PRIVATE
      CONFIG_VERSION="${QUICKJS_VERSION}")
    target_link_libraries(aquascope_test_script PRIVATE OpenSSL::Crypto)
    add_test(NAME SCRIPT.core COMMAND aquascope_test_script)

    add_executable(aquascope_test_script_console tests/test_script_console.cpp
      ${CMAKE_CURRENT_SOURCE_DIR}/src/tools/script_console.cpp
      ${CMAKE_CURRENT_SOURCE_DIR}/src/script/host.cpp
      ${CMAKE_CURRENT_SOURCE_DIR}/src/storage/atomic_file.cpp
      ${QUICKJS_DIR}/quickjs.c
      ${QUICKJS_DIR}/cutils.c
      ${QUICKJS_DIR}/libregexp.c
      ${QUICKJS_DIR}/libunicode.c
      ${QUICKJS_DIR}/libbf.c)
    target_include_directories(aquascope_test_script_console PRIVATE
      ${CMAKE_CURRENT_SOURCE_DIR}/src/tools
      ${CMAKE_CURRENT_SOURCE_DIR}/src/script
      ${CMAKE_CURRENT_SOURCE_DIR}/src/storage
      ${QUICKJS_DIR})
    target_compile_definitions(aquascope_test_script_console PRIVATE
      CONFIG_VERSION="${QUICKJS_VERSION}")
    target_link_libraries(aquascope_test_script_console PRIVATE OpenSSL::Crypto)
    add_test(NAME ADV.console COMMAND aquascope_test_script_console)
  endif()
  else()
    message(STATUS "Compression libraries incomplete: DEP.CODEC probe target skipped")
  endif()
endif()
