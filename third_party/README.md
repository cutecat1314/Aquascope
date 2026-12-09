# HarmonyOS native dependencies

`code_forge/` is vendored from the existing 10.11.0 dependency. The local changes
relax its Dart SDK metadata to the installed OHOS toolchain and include `ohos`
in the editor's mobile input, suggestions, and touch behavior. Its Rust API and
generated bridge are unchanged. Keep `flutter_rust_bridge` pinned to 2.12.0.
The crate's `Cargo.lock` pins the native dependency graph.

`flutter_js/` comes from the existing published 0.8.7 dependency, preserving its
MIT license and existing platform implementations. Only two Dart branches are
changed: select QuickJS on OHOS and load `libfastdev_quickjs_runtime.so` on OHOS.
The app's request/response scripting and JS toolbox use the same public factory.

`quickjs-c-bridge/` is the author's [native bridge source](https://github.com/abner/quickjs-c-bridge/tree/7204d9bf1afbe0550d51d7decdcce398b2c22e1a)
at revision `7204d9bf1afbe0550d51d7decdcce398b2c22e1a`, including QuickJS
2021-03-27. Preserve the copyright/license headers in the QuickJS sources.
The standalone bridge repository contains no top-level license file; this
provenance record does not add or change its licensing terms.
Local patches:

- Explicit pointer-to-integer cast in stack address retrieval for modern Clang.
- Return integer zero from `JS_GetClassID` for non-object values.
- Export `jsSetMemoryLimit`, required by flutter_js 0.8.7's Dart FFI declarations.

The unmodified upstream `cxx/libfastdev_quickjs_runtime.cpp` SHA-256 is
`677af49b8e59ab71c2ffb3f8b27e9c375a57c2460c88f05310c3e43906f317f9`.

`zstd/` contains the `common`, `compress`, and `decompress` native sources and
headers from the existing `zstandard_native` 1.5.6 dependency. Its
[upstream revision and backport](zstd/UPSTREAM_ZSTD.md) and BSD license are
preserved. Dart uses that package's existing bounded streaming codec, not a new
unbounded decompression implementation.

`ohos/entry/src/main/cpp/CMakeLists.txt` compiles QuickJS and zstd directly with
the OHOS NDK. `ohos/build-native.ps1` builds the editor crate for
`aarch64-unknown-linux-ohos` using the NDK Clang wrapper, following the
[Rust target documentation](https://doc.rust-lang.org/stable/rustc/platform-support/openharmony.html).
No Android `.so` files are reused. The HAP contract test checks the actual
packaged ARM64 libraries, their FFI entrypoints, and runtime dependencies.
