# mihomo on HarmonyOS — P0 scaffold

The kernel source, build scripts and P0 checks live here. The shipping ArkTS
copies, native libraries and YAML are integrated into `ohos/entry`; CTest and
HAP gates check that integration. See `docs/P0-ENTRY-INTEGRATION.md`.
The authorized API 26 device run passed all six P0 items, including 20 cycles,
bidirectional TUN TCP/UDP, fake-IP DNS and explicit recovery. Evidence and limits
are recorded in `docs/P0-DEVICE-VALIDATION-20261216.md`. P1 has started; its first
change loads the saved config before the packaged default and records Ability
startup time. See `docs/P1-STARTUP-RECOVERY-20261216.md` for its tests and device
baseline. Automatic recovery and profiling remain incomplete.

```
mihomo/
  core/                 Go bridge + build scripts + version lock + config templates
    mihomo-bridge/      c-shared entry (mihomo_init / _start / _stop / ...)
    config/             config.min.yaml (device), config.host.yaml (host check)
    build_so.ps1        arm64 cross build, per-flavour output
    VERSIONS.lock       pinned mihomo / Go / NDK versions and sha256 of every artifact
  bridge/napi/          C++ NAPI module that dlopens libmihomo.so at runtime
  tools/                build/verify/host-check/typecheck scripts + p0_check.ps1
    device/             P0 device acceptance scripts (run-all.ps1 + 6 items) and their selftest
    stub/               stub external-controller + P1-P5 contract test + captured fixtures
  app/ets/              ArkTS layer (bridge wrapper, controller, REST client, VPN ability)
    data/ApiContracts.ets   P1-P5 endpoint + payload contracts, checked against kernel source
  build/                generated only: arm64/debug, arm64/release, host, logs, evidence
  .tools/               generated only: Go toolchain, module cache, NDK junction, mihomo source
```

## Build the kernel (arm64)

```powershell
$env:DEVECO_SDK_HOME = 'D:\DevEco Studio\sdk'
powershell -NoProfile -ExecutionPolicy Bypass -File mihomo/core/build_so.ps1              # debug  -> build/arm64/debug/libmihomo.so
powershell -NoProfile -ExecutionPolicy Bypass -File mihomo/core/build_so.ps1 -Release     # release -> build/arm64/release/libmihomo.so
```

Prerequisite: bootstrap Go 1.23.11 under `.tools/go`. The script fetches and
builds the pinned official OpenHarmony Go 1.24.5 fork (revision in
`core/VERSIONS.lock`), prepares an NDK junction for the SDK path, then builds
with `GOOS=openharmony GOARCH=arm64 CGO_ENABLED=1`,
`-buildmode=c-shared -tags with_gvisor`. The ELF and HAP gates require
general-dynamic TLSDESC relocations: a stock Linux Go build linked successfully
but failed `dlopen` on the API 26 device.
The build also generates a hash-checked gVisor overlay for OHOS VPN descriptors
that reject `Fstat`: socket detection falls back to `SO_TYPE`/`ENOTSOCK`.
It preserves gVisor and leaves the upstream module cache unchanged.

## Build the NAPI bridge

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File mihomo/tools/build_napi.ps1
```

Produces `build/arm64/libmihomo_napi.so`. It must NOT link `libmihomo.so`: it
`dlopen`s the kernel at runtime so a kernel swap never needs a bridge rebuild.
The script asserts that, plus the load-time `napi_module_register` import and the
`.init_array` section that registers the module.

## Host checks (no device required)

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File mihomo/tools/p0_check.ps1   # all 12 steps, exit 0 = green
powershell -NoProfile -ExecutionPolicy Bypass -File mihomo/tools/bridge_host_check.ps1  # actual C ABI init, auth, repeated start/stop
powershell -NoProfile -ExecutionPolicy Bypass -File mihomo/tools/host_rest_check.ps1  # Windows kernel from the same source
powershell -NoProfile -ExecutionPolicy Bypass -File mihomo/tools/typecheck_arkts.ps1  # static check of core/, data/, vpn/
powershell -NoProfile -ExecutionPolicy Bypass -File mihomo/tools/check_redlines.ps1   # the five hard constraints, 18 checks
powershell -NoProfile -ExecutionPolicy Bypass -File mihomo/tools/check_contracts.ps1  # ApiContracts.ets vs kernel routes
powershell -NoProfile -ExecutionPolicy Bypass -File mihomo/tools/stub/test_stub_contract.ps1  # P1-P5 client vs stub
powershell -NoProfile -ExecutionPolicy Bypass -File mihomo/tools/device/test_device_scripts.ps1  # device scripts selftest
```

Every command above uses `powershell` (Windows PowerShell 5.1): `pwsh` is not installed
on this machine, so `pwsh -File ...` would fail before running anything.
`p0_check.ps1` runs every one of the above plus the two arm64 builds, the NAPI build and
both artefact verifications.

`host_rest_check.ps1` starts the kernel with `core/config/config.host.yaml`,
waits for readiness, then records `/version`, `/configs`, `/proxies` and a
401 for an unauthenticated request into `build/evidence/`.

## Device acceptance (needs a device)

Six items, one command, evidence in `build/device-evidence/<timestamp>-run-all/`:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File mihomo/tools/device/run-all.ps1 -BundleName <bundle> -Secret <from the smoke page>
```

Exit 0 = all passed, 1 = a real failure, 2 = nothing failed but something is `blocked`
(no device, no secret, app module not integrated). `blocked` is never reported as success.
Full procedure, per-item criteria and evidence format: `docs/P0-DEVICE-RUNBOOK.md`.

**Historical status 2026-12-16 18:54: all six items were `blocked`.** A device was attached
(`5MT0226331013880`, Mate 80 Pro Max / `SGT-AL10` / API 26) but the installed bundle
`com.aquascope.app` did not declare `MihomoVpnAbility`. This was the earlier package,
before the authorized entry integration. Evidence from that run:
`mihomo/build/device-evidence/20261216-185436-run-all/` (`RUN_ALL_BLOCKED failed=0 blocked=6`, exit 2).
Earlier runs without a device also exited 2 with every item `blocked`.

The device is a retail build: `hdc smode` and `hdc target mount` are refused, `/data` is
`nosuid,nodev`, and NDK binaries in `/data/local/tmp` cannot be executed — so the kernel can only be
driven by an ability inside the installed HAP. See `docs/P0-DEVICE-RUNBOOK.md` §0.1.

## Entry integration and rebuilding

This wiring is now present. After changing the canonical sources or rebuilding
the kernel/bridge, refresh the copies and run the full CI gate.

1. Copy `app/ets/*` into `ohos/entry/src/main/ets/mihomo/`.
2. Copy `build/arm64/libmihomo_napi.so` and `build/arm64/release/libmihomo.so`
   into `ohos/entry/libs/arm64-v8a/`.
3. Copy `core/config/config.min.yaml` into `ohos/entry/src/main/resources/rawfile/`.
4. Declare the extension ability in `module.json5`:

```json
"extensionAbilities": [
  {
    "name": "MihomoVpnAbility",
    "srcEntry": "./ets/mihomo/vpn/MihomoVpnAbility.ets",
    "type": "vpn",
    "exported": false
  }
]
```

5. Register `mihomo/pages/MihomoIndex` in `main_pages.json`, retaining `pages/Index`
   and `VpnTunnelAbility`.
6. Register `libmihomo_napi.so` in the entry dependency list with its declarations
   under `src/main/cpp/types/libmihomo_napi/`. The NAPI registration name is `mihomo_napi`.

Permissions are `INTERNET`, `KEEP_BACKGROUND_RUNNING` and `GET_NETWORK_INFO` (the latter was
explicitly approved by the user on 2026-12-18 for the `event network-change` script trigger,
which listens through `connection.createNetConnection()`), matching the API 26 application
contract. The system handles VPN authorization when the app starts the extension.

```powershell
python tool/check_mihomo_entry.py
powershell -NoProfile -ExecutionPolicy Bypass -File tool/ci_native.ps1
```

These checks do not install an app or start a VPN. The separately authorized device
run installed the package and exercised it; use the dated device report for its
actual results and pending acceptance items.
