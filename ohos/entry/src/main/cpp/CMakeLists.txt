cmake_minimum_required(VERSION 3.5.0)
project(entry)

set(NATIVERENDER_ROOT_PATH ${CMAKE_CURRENT_SOURCE_DIR})

include_directories(${NATIVERENDER_ROOT_PATH})

add_library(entry SHARED entry.cpp)

target_link_libraries(entry PUBLIC libace_napi.z.so libhilog_ndk.z.so dl)
