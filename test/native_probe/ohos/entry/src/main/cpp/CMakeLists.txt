cmake_minimum_required(VERSION 3.5.0)
project(aquascope_probe)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

set(NATIVE_BACKEND ${CMAKE_CURRENT_SOURCE_DIR}/../../../../../../../native-backend)

add_library(aquascope_probe SHARED
  napi_init.cpp
  ${NATIVE_BACKEND}/src/core/core.cpp
  ${NATIVE_BACKEND}/src/binding/async_job.cpp
  ${NATIVE_BACKEND}/src/binding/event_bridge.cpp
  ${NATIVE_BACKEND}/src/binding/environment_lifetime.cpp
)

target_include_directories(aquascope_probe PRIVATE
  ${NATIVE_BACKEND}/include
  ${NATIVE_BACKEND}/src/binding
)

target_compile_definitions(aquascope_probe PRIVATE AQUASCOPE_PLATFORM_OHOS=1)

target_link_libraries(aquascope_probe PUBLIC libace_napi.z.so libc++_shared.so)