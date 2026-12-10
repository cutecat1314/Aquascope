# quickjs-c-bridge provenance

Vendored from the author's native bridge source at revision
`7204d9bf1afbe0550d51d7decdcce398b2c22e1a`
(<https://github.com/abner/quickjs-c-bridge/tree/7204d9bf1afbe0550d51d7decdcce398b2c22e1a>),
which bundles QuickJS `2021-03-27` (see `cxx/quickjs/VERSION`).

## Licensing

The bridge repository carries no top-level license file, and this record does
not add or change its terms. The QuickJS sources under `cxx/quickjs/` keep their
upstream MIT copyright headers (`Copyright (c) 2017-2021 Fabrice Bellard`,
`Copyright (c) 2017-2021 Charlie Gordon`); `cxx/quickjs/quickjs.c` is the file
the dependency check reads as license material. Do not strip those headers when
patching.

## Local patches

- Explicit pointer-to-integer cast in stack address retrieval for modern Clang.
- Return integer zero from `JS_GetClassID` for non-object values.
- Export `jsSetMemoryLimit`, required by the ArkTS runtime's FFI declarations.

The unmodified upstream `cxx/libfastdev_quickjs_runtime.cpp` SHA-256 is
`677af49b8e59ab71c2ffb3f8b27e9c375a57c2460c88f05310c3e43906f317f9`.

## Build

`ohos/entry/src/main/cpp/CMakeLists.txt` compiles `cxx/quickjs/quickjs.c` and
`cxx/libfastdev_quickjs_runtime.cpp` into `libfastdev_quickjs_runtime.so` with
the OHOS NDK. No prebuilt binary from the upstream repository is used.
