# 性能基线与回归阈值（主机）

本轮只建立主机基准与采集口径，不把主机数字当作设备结论，也不因为首轮数字“看起来差”就调阈值。设备侧仍需按[设备验收矩阵](ohos-device-acceptance-matrix.md)单独验收。

## 入口与运行

- 基准程序：`build/native-host/aquascope_test_perf.exe`（CTest `PERF.p2`）。
- 采集脚本：`tool/bench_native.py`，默认 5 次、丢弃一次预热，输出 `build/perf/<YYYYMMDD>/host-p2.json`，包含每个指标的 median/P95 与全部样本。
- 首次基线：`tool/perf_baseline.json`（本轮生成，仅记录，不作为门禁）。
- 可选回归检查：`python tool/bench_native.py --check`。仅当同时超过基线的 2 倍且绝对差大于 5 ms 才判回归，避免共享主机噪声误报。
- 门禁集成：`tool/ci_native.ps1 -Perf` 为非阻断阶段；`-PerfCheck` 才因回归失败。默认完整门禁不运行基准。

## 覆盖

| ID | 指标 | 说明 |
| --- | --- | --- |
| P2-PERF-01 | `add1000`、`summary`、`queryAll` | 索引写入 1000 条、摘要、全量分页 |
| P2-PERF-02 | `connect200`、`accept200` | 200 连接建立/接受 |
| P2-PERF-03 | `append1MiB`、`flush1MiB` | 正文存储 1 MiB 分块写入与 flush |
| P2-PERF-04 | `push300`、`popLatencyAvg` | 事件桥背压与出队延迟 |
| P6-PERF-01 | `wildcard200k`、`regex20k` | 200 个主机 × 1000 条通配规则，以及 20k 次 URL 正则匹配 |
| P6-PERF-02 | `encodeDecode2000` | 2000 条 h2 请求头的 HPACK 编码 + 解码 |

## 首轮基线（Windows 主机，2026-12-10）

| 指标 | median |
| --- | --- |
| add1000 | 0.945 ms |
| summary | 0.109 ms |
| queryAll | 0.237 ms |
| connect200 | 11.339 ms |
| accept200 | 0.015 ms |
| append1MiB | 8.737 ms |
| flush1MiB | 2.045 ms |
| push300 | 0.321 ms |
| popLatencyAvg | < 0.001 ms |
| wildcard200k | 1742.857 ms |
| regex20k | 64.642 ms |
| encodeDecode2000 | 29.819 ms |

## 覆盖缺口（本轮未建立基准）

- HTTP/1.1 与 HTTP/2 端到端转发吞吐/延迟：需要真实代理会话与源站，当前协议测试只验证正确性；设备侧必须单独测量。
- gzip/br/zstd 解压：解压入口只做预览限额，缺少稳定的压缩样本生成器；主机数字也不代表设备解码成本。
- 历史会话加载、HAR/zip 导出：依赖临时存储与文件系统，尚未建立固定样本。
- 规则匹配的完整链路：当前基准覆盖 `HostPatternMatches` 与 `std::regex`，未覆盖 `runtime/rule_engine.cpp` 的组合规则执行。

## 已标记的隐患（未优化）

1. `native-backend/src/net/upstream.cpp` 的 `BypassMatcher::ShouldBypass` 与 `HostsResolver::Resolve` 逐条线性扫描；200k 次通配匹配约 1.74 s，规则数量增长时每个请求都会重复该成本。
2. `native-backend/src/runtime/rule_engine.cpp` 每次 Exchange 遍历全部规则并逐条 `Matches`，没有按主机/URL 前缀建索引。
3. `native-backend/src/query/capture_index.cpp` 的分页查询与历史加载仍是线性切片；P2 基线的 1000 条规模不足以暴露更大历史下的退化。
4. 上游响应正文在 `ProtocolSession::Exchange` 中整段缓冲（含 h2 路径），大正文内存峰值随响应线性增长，尚无流式上限基准。

以上只记录证据，不在本轮做未经验证的优化。
