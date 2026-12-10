# 自托管 Windows 门禁工作流

`publish-unsigned.yml` 保持不变。新增 [`.github/workflows/native-gate.yml`](../.github/workflows/native-gate.yml) 在自托管 Windows runner 上复现完整门禁，因为 `compatibleSdkVersion: 26.0.1`、`runtimeOS: HarmonyOS` 依赖本机 DevEco SDK 与 MSYS2 工具链，公开托管镜像没有对应 SDK。

## 触发与并发

- `push` 到 `main`/`master`、任意 `pull_request`、`workflow_dispatch`。
- 并发组按工作流与 ref 隔离；PR 触发时取消旧运行，分支推送不取消，避免丢失证据。
- 可选输入：`perf` 运行非阻断性能阶段，`perf_check` 启用基线回归阻断。

## Runner 标签与前置安装

所需标签：`self-hosted`、`windows`、`x64`、`aquascope`。

runner 机器必须预装：

1. DevEco Studio 6.9 GB SDK，仓库变量 `DEVECO_SDK_HOME` 指向 SDK 根目录。
2. MSYS2 ucrt64：`cmake.exe`、`ninja.exe`；`usr/bin` 下的 `perl.exe`、`make.exe`、`dash.exe`。
3. Python（建议 3.12，与 CTest 固定的 gzip 字节一致）、Node.js（DevEco 自带或独立安装均可）。
4. `ohos/build-profile.json5` 与签名材料只放在 runner 本机，**不提交**；工作流只检查文件存在，不读取内容，也不打印任何签名/凭据。

预检失败时任务立即非零退出，并在日志中列出缺失项。

## 失败语义与证据

- `tool/ci_native.ps1` 任一步失败都会非零退出；工作流不使用 `continue-on-error` 掩盖门禁失败（证据收集步骤除外）。
- 证据上传到 artifact `native-gate-evidence`：`build/ci/gate.log`、`build/ci/audit.log`、`build/ci/hap-sha256.txt`。
- Step summary 分开记录“组件测试 / 构建与包 / 整体审计”三类结论；`unverified=11` 等设备项原样出现在审计行，不用一个绿色对勾掩盖。
- 工作流不接触 `.sign/**`、不打印 `ohos/build-profile.json5`、不提交 `local.properties`。

## 首次接入验证

1. 在 runner 上确认 `DEVECO_SDK_HOME`、MSYS2 路径与 `ohos/build-profile.json5` 存在。
2. 手动 `workflow_dispatch` 运行一次，确认预检、完整门禁、证据上传全部成功。
3. 检查 artifact 中 `hap-sha256.txt` 与本地 Debug/Release 产物一致。
4. 打开 Step summary，确认组件、包与审计三类结论分开显示，且审计仍为 `unverified=11`。
5. 推送一个故意失败的 PR（例如临时改坏一个断言）验证门禁确实非零退出，然后回滚。

## 已知边界

- 设备/VPN 验收不在本工作流内；`unverified` 不会因为 CI 变绿而减少。
- runner 的 `ohos/build-profile.json5` 若缺失，Hvigor 无法完成 Debug/Release 包检查；这属于环境前置，不是工作流放宽。
- 性能阶段仍只采集主机数据；设备性能必须在设备验收中单独测量。
