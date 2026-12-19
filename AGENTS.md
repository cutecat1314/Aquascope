# AGENTS.md

## Current target: independent native HarmonyOS application

- The active application uses ArkTS/ArkUI in `ohos/entry/src/main/ets` and C/C++ in `native-backend` plus the N-API adapter in `ohos/entry/src/main/cpp`.
- User decision: HarmonyOS is fully independent. The archived cross-platform source trees (`lib/`, `android/`, `ios/`, `macos/`, `linux/`, `windows/`, root `assets/`, Flutter build outputs and `third_party/flutter_js` + `third_party/code_forge`) have been removed by explicit cleanup request. Do not re-introduce Flutter/Dart code or toolchain usage. `third_party/brotli`, `third_party/zstd` and `third_party/quickjs-c-bridge` are required native vendor dependencies.
- Main entry: `EntryAbility.ets` (`UIAbility`) -> `pages/Index.ets` -> `NativeUiStore` -> `NativeCore.ets` -> N-API `NativeBackend` -> `AppServices`. The P0 core C ABI is retired (`contracts/core-abi.json`); path/prefs helper C APIs remain supported.
- Version policy: API 26 / 26.0.0.105 Release is the compile, target and acceptance baseline (`targetAPIVersion=260000026`, `apiReleaseType=Release`); API 20–25 is the downlevel compatibility range with floor `minAPIVersion=60000020` (HarmonyOS 6.0); API 27+ is forward adaptation and must not be claimed without its own SDK/device verification. Do not reintroduce API 12–19 compatibility work.
- Build: `pwsh -NoProfile -ExecutionPolicy Bypass -File ohos/build-native.ps1 -Configuration Debug` (or Release). Set `DEVECO_SDK_HOME` to the DevEco SDK root. Hvigor uses DevEco's bundled Node.
- Full code/build checks: `pwsh -NoProfile -ExecutionPolicy Bypass -File tool/ci_native.ps1`. This runs CMake/CTest, native dependency and data contract tests, ArkTS SDK substitute tests, compatibility samples, Debug/Release HAP and functional audit. `-HostOnly` excludes HAP construction and is not package acceptance.
- Contracts: `python tool/contract_extract.py` reads C++/ArkTS catalogs; `python tool/storage_inventory.py` uses the frozen storage contract and native tables. Use `--check` in verification. Preserve the native 23 methods, 44 features, 13 operations and 8 MCP tools (the 51-tool embedded capture surface is retired).
- Use interceptors for traffic mutations and retain priority/registration order, wildcard rules and synthetic response behavior. Update persisted serializers/config managers along with behavior.
- Storage: `SupportRoot=context.getApplicationContext().filesDir（应用级；VPN 状态仍用模块级 context.filesDir）`, `ProxyConfigRoot=SupportRoot/.aquascope`; 26 path entries in `contracts/baseline/storage.json` (`request_surge.json` / `request_plugin.json` are the Surge-compatibility documents; `mihomo/connection-history.json` / `mihomo/connection-favorites.json` are the A2 mihomo snapshot libraries). Preserve existing files and old preference encodings; the `flutter.` key prefix is data compatibility, not an engine dependency.
- A passing component test or successful HAP build does not prove production integration. Keep missing functionality as blocking audit entries. The native audit must pass before P7; device/VPN operations require the separate authorized stage.
- Never read or print signing secrets (`.sign/**` or signing sections). Do not read the root `ohos/build-profile.json5` without explicit user authorization; when authorized, inspect or change only nonsecret version fields and never output signing configuration. Keep generated build outputs out of source changes unless packaging is the task.

## Project-Specific Guardrails For Agents

- Do not store runtime defaults in source-only constants if equivalent persisted config exists; update the relevant manager/config serializer too.
- When adding traffic features, prefer a new/interposed interceptor instead of branching deep inside handlers.
- Preserve wildcard URL rule semantics (`*` expansion, escaped `?`) used by rewrite/map rule matchers.
- `test/` contains only native/ohos node and python tests plus fixtures (`fixtures/`, `support/`, `native_probe/`); keep them aligned with `tool/ci_native.ps1`.
- Ignore generated/build artifacts unless the task explicitly targets packaging.
