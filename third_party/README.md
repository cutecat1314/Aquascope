# HarmonyOS native dependencies

Three dependencies are vendored in-tree so an offline clone still builds. Each
one has a provenance record next to its sources; `tool/deps_inventory.py --check`
fails if a record, pin or license file goes missing.

## `brotli/`

Brotli v1.1.0 from <https://github.com/google/brotli/tree/v1.1.0>. Only
`c/common` and `c/dec` are compiled; the upstream MIT `LICENSE` is retained.
The source archive SHA-256 is recorded in `brotli/AQUASCOPE-SOURCE.md`.

## `zstd/`

Zstandard `common`, `compress` and `decompress` sources at base revision
`d7ee3207cc0db53f78fc6a69babc80747b1b7658` (reported version 1.5.7) with the
upstream backport `3f8f9b3f89244638f10bca664c120fd28cb14efe`. The BSD `LICENSE`
is retained and `zstd/UPSTREAM_ZSTD.md` records the revisions.

## `quickjs-c-bridge/`

The author's native bridge at revision
`7204d9bf1afbe0550d51d7decdcce398b2c22e1a`, bundling QuickJS `2021-03-27`.
`quickjs-c-bridge/AQUASCOPE-SOURCE.md` records the revision, the local patches
and the QuickJS MIT headers that serve as license material — the bridge
repository has no top-level license file and none is invented here.

## Not vendored

- **OpenSSL 3.0.15** for OHOS: `tool/build_openssl_ohos.ps1` uses a verified
  archive from `build/deps-cache/` when present, otherwise fails with the
  expected path and SHA-256 unless `-AllowDownload` is explicit. It then builds
  static `libssl.a`/`libcrypto.a` for `aarch64-linux-ohos`. Host builds use the
  MSYS2 OpenSSL through `find_package`. The cache lives under the ignored
  `build/` directory and archives must not be committed.
- **zlib, zstd, brotli on the host**: taken from MSYS2, required by
  `native-backend/production_sources.cmake`. They are build-host libraries, not
  shipped artifacts, so they are recorded rather than pinned.
- **DevEco SDK native 26.0.0.105** (API 26, Release): provides the OHOS clang 15.0.4
  toolchain and the sysroot `libz.so`. `tool/sdk_version_check.py` asserts the
  installed `oh-uni-package.json` matches this version; `tool/artifact_hashes.py`
  records the SDK and API fields with each HAP fingerprint.

See `docs/native-dependencies.md` for the full table, versions and refresh
instructions.
