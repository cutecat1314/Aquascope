# 协议解析健壮性与 sanitizer

采集日期：2026-12-11。本文件记录确定性畸形语料覆盖、本轮修复，以及 sanitizer 在本机的实际可用性。

## 1. 确定性语料（随 CTest 运行）

不使用网络、随机种子或时间驱动输入；所有截断循环都从固定样本生成，失败时返回稳定错误码而不是崩溃。

| 套件 | 新增覆盖 |
| --- | --- |
| `HTTP1.parser`（`native-backend/tests/test_http1.cpp`） | 非法头名/头值、缺冒号、双空格请求行、仅接受 HTTP/1.0/1.1、非法状态码与版本、超限头部（含已收到结束符的情况）、冲突/溢出 Content-Length、chunk 长度溢出/截断/错误终止符、每个合法 chunk 前缀 |
| `HTTP2.core`（`native-backend/tests/test_http2.cpp`） | 9 字节头与 payload 的每个截断点、流 ID 约束、SETTINGS ACK 带负载、PING 长度、WINDOW_UPDATE/RST_STREAM 长度、SETTINGS 残项、零窗口增量、HPACK 索引 0/越界/非法索引/整数截断/字面量截断/Huffman 截断/前缀回放/动态表上限、HEADERS 后非 CONTINUATION 与无打开块的 CONTINUATION |
| `ohos_vpn_regression_test.cjs` | TCP 头 0–19 字节截断不抛异常且不返回头；UDP 声明长度超过数据报被拒绝；保留既有 IP/IHL/总长度/分片/TCP 选项长度用例 |

尚未覆盖：QUIC、真实网络随机变异、设备端模糊测试。TLS record/ClientHello 需要区分两条路径：Native TLS 握手完全交给 OpenSSL；VPN 的按域名分流另有 ArkTS 自写 record/ClientHello(SNI) 解析，已在 R4 补确定性语料（见下）。IPv6 不做转发/重组，但扩展头链与分片已有边界用例。

## 1.1 R4 新增：ArkTS TLS/SNI 与 IPv6（2026-12-11）

**前提核对**：提示词 4 的“TLS 若完全交给 OpenSSL”只适用于 native 握手；`ohos/entry/src/main/ets/vpn/VpnHost.ets` 确实自写 TLS record、handshake 长度、cipher/compression/extension/SNI 解析。因此没有伪造“OpenSSL 语料”，而是给真实自写解析补语料。经用户批准，最小修改 `VpnHost.ets`、`VpnPacket.ets` 与 `test/ohos_vpn_regression_test.cjs`；未改 native TLS 校验、未实现 IPv6 转发或重组。

| 目标 | 新增检查/用例 | 行为 |
| --- | --- | --- |
| TLS record / ClientHello | 合法 SNI；ClientHello 从 0 到全长的每个截断前缀；非法 record 版本、零长度、record >16384、声明长度超过输入；SNI list/extension 长度不一致；空主机名；非法主机名字节 | 不抛异常、不把截断当完整主机；合法 `api.example.test` 仍可用于既有分流 |
| IPv6 基础头 | 长度 <40、版本非 6、payload length 超过实际数据 | `v6ChainStatus=1`，不生成 ICMPv6 应答 |
| 扩展头 | Hop-by-Hop(0)、Routing(43)、Destination(60)、Fragment(44)、AH(51)、ESP(50)、No Next Header(59)、嵌套链、截断链、长度 0/超大、超过 16 层 | 合法链有界通过；非法/超长链拒绝；ESP 因后续不透明而停止，绝不解释为 TCP/UDP |
| IPv6 分片 | M flag、非零 Fragment Offset、保留位 | `isV6Fragment=true`，`handlePacket` 计数后丢弃，不重组、不回 ICMP、不建会话；保留位非法同时链校验失败 |

`node --test test/ohos_vpn_regression_test.cjs`：**16/16 pass**（原 13 个测试 + 3 个新增顶层用例；断言数增加，未删除旧用例）。

变异：把 `payloadEnd > data.length` 改为 `false` 后，IPv6 链用例失败（KILLED）；恢复。把 record 的 `record + 5 + length > 65536` 边界改为 `false` 后，对应畸形 record 断言失败（KILLED）；恢复。日志 `build/r4-vpn-parser.log`、`build/r4-v6-mutation.log`。

这些是**确定性畸形语料**，不是模糊测试，也没有证明 OpenSSL 自身或设备内核 IPv6 栈的安全性。

## 2. 语料发现并修复的问题

1. `http1/parser.cpp`：头部结束符已到达但总大小超过 64 KiB 时原先仍会解析；现在统一返回 `head_too_large`。
2. `http1/parser.cpp`：`strtoull` 的 `ERANGE` 未检查，超长 chunk/content-length 可能被当成最大值；现在拒绝。
3. `http1/parser.cpp`：请求/响应版本只检查 `HTTP/` 前缀，`HTTP/9` 也会进入后续流程；现在只接受 HTTP/1.0、HTTP/1.1。
4. `http1/parser.cpp`：头名仅拒绝空格，头值允许裸控制字符；现在按 token 与可见字符/制表符校验。`Content-Length` 还必须是可解析的十进制数；冲突的重复长度返回 `conflicting_content_length`，完全相同的重复值保持兼容。
5. `http2/frame.cpp`：PING、WINDOW_UPDATE、RST_STREAM 的 payload 长度未校验；PING/GOAWAY 的流 ID 未强制为 0。
6. `http2/hpack.cpp`：对端可把动态表上限更新到任意 64 位值；现在不得超过解码器初始 advertised maximum（4096），否则 `hpack_table_size_too_large`。

## 3. 变异验证

- 去掉 `ParseHead` 的 `end + 4 > kMaxHeadBytes` 检查后，`oversized head rejected before allocation of a parsed record` 失败。
- 去掉 HPACK 上限检查后，`HPACK oversized dynamic table update is rejected` 失败。
- 去掉 PING 长度检查后，`ping wrong length` 断言失败。
- 2026-12-11 对其余修复逐项临时回退并重编译运行对应可执行文件，随后恢复原文：请求版本、响应版本、完整头名 token、头值控制字符、Content-Length `ERANGE`、chunk `ERANGE`、PING/GOAWAY 流 ID、PING/WINDOW_UPDATE/RST_STREAM 长度均为 **KILLED**（新用例失败）。仅退回头名第一段空格检查时，后续 token 循环仍会拒绝非法字符，因此该单项变异存活；删除完整 token 循环后，新增的 `X-Bad@Name` 用例失败。冲突重复长度的变异验证为删除整个重复检查后 `conflicting duplicate Content-Length fields rejected` 失败。
- 这些变异均在验证后恢复，不保留在工作区。

## 4. ASan/UBSan

CMake 新增默认关闭的 `AQUASCOPE_SANITIZE=ON`，仅用于宿主 GCC/Clang：

```powershell
$env:PATH = 'C:\msys64\ucrt64\bin;' + $env:PATH
cmake -S native-backend -B build/native-sanitize -G Ninja `
  -DCMAKE_BUILD_TYPE=Debug -DAQUASCOPE_SANITIZE=ON
cmake --build build/native-sanitize
ctest --test-dir build/native-sanitize --output-on-failure
```

本机 sanitizer 可用性核查（2026-12-11 复核，结论是**不可运行**，本轮不声称 sanitizer 通过）：

| 检查 | 结果 |
| --- | --- |
| GCC | `gcc.exe (Rev6, Built by MSYS2 project) 16.2.0` |
| `C:\msys64` 下 `*asan*` / `*ubsan*` 文件（`-Recurse -Depth 3` 全盘名匹配） | 0 个，缺 `libasan`/`libubsan`，链接必然 `cannot find -lasan` |
| clang | `clang++.exe` 存在，资源目录 `ucrt64\lib\clang\23\lib\windows` 只有 `libclang_rt.builtins/fuzzer/fuzzer_interceptors/fuzzer_no_main/profile`，**没有** `libclang_rt.asan-*` / `ubsan-*` |
| libFuzzer 路线 | `clang++ -fsanitize=fuzzer` 直接报 `unsupported option '-fsanitize=fuzzer' for target 'x86_64-w64-windows-gnu'`（Windows 上只有 MSVC ABI 目标支持），因此也拿不到覆盖引导模糊测试 |
| MSVC | PATH 上没有 `cl.exe`，无法走 `/fsanitize=address` |

因此本轮没有声称完成 sanitizer 运行。CMake 的编译/链接探测会在运行库缺失时给出明确错误，而不是生成看似成功的配置；实测 `-DAQUASCOPE_SANITIZE=ON` 配置结果为：

```
-- Performing Test AQUASCOPE_HAVE_SANITIZER - Failed
CMake Error at CMakeLists.txt:26 (message):
  AQUASCOPE_SANITIZE requested but the toolchain lacks ASan/UBSan runtime;
  install compiler-rt/libasan or use a toolchain that provides it
```

安装对应 `mingw-w64-ucrt-x86_64-clang` 的 compiler-rt ASan/UBSan 运行库（或安装带 C++ AddressSanitizer 组件的 MSVC）后，应在独立构建目录运行完整 CTest；不要把该目录用于 HAP 交叉编译。

### R4 复核与可复现安装路径（2026-12-11）

重新核对：`Get-Command cl.exe` 为空；`C:\Program Files\Microsoft Visual Studio` 与 `C:\Program Files (x86)\Microsoft Visual Studio` 不存在；`wsl.exe --status` 输出未安装适用于 Linux 的 Windows 子系统，退出码 50。因此本轮**仍未运行 ASan/UBSan**，也没有安装系统级工具链（按停止条件升级给用户）。未重复安装 compiler-rt。

可在另一台获授权机器任选一条路径：

**(a) MSVC（推荐给 Windows 主机）**：安装 Visual Studio 2022/2026 的“使用 C++ 的桌面开发”，勾选 **C++ AddressSanitizer** 与 Windows SDK；在 “x64 Native Tools Command Prompt” 中确认 `cl.exe` 可见，然后：

```powershell
cmake -S native-backend -B build/native-sanitize -G Ninja `
  -DCMAKE_BUILD_TYPE=Debug -DAQUASCOPE_SANITIZE=ON `
  -DCMAKE_CXX_COMPILER=cl.exe -DCMAKE_C_COMPILER=cl.exe
cmake --build build/native-sanitize
ctest --test-dir build/native-sanitize --output-on-failure
```

若项目的 GCC 专用编译选项不被 MSVC 接受，先记录为构建适配问题，不要关闭 sanitizer 或跳过失败用例；本轮不预先声称该路径一定无需修改 CMake。

**(b) WSL2/Linux**：在获批的 WSL2 Ubuntu 24.04 上安装 `build-essential cmake ninja-build libssl-dev zlib1g-dev libzstd-dev libbrotli-dev python3.12`，使用 GCC 13+ 或 clang 18+ 的 ASan/UBSan，在独立目录执行同一组 `cmake -S native-backend -B build/native-sanitize -DAQUASCOPE_SANITIZE=ON`、构建与 `ctest`。需要先按该发行版说明启用 WSL2（本机当前未安装，不能在本轮执行）。

**(c) 明确不可用**：在具备上述任一工具链前，状态保持 `blocked: sanitizer runtime unavailable`；不得写成“ASan/UBSan 通过”，也不得以 `detect_leaks=0` 掩盖泄漏。

模糊测试同样**未运行**：只有在工具链支持 `-fsanitize=fuzzer` 后才可为 HTTP/1.1 头、`DecodeChunked`、HPACK、HTTP/2 帧建立独立 harness，固定 `-runs`/`-max_total_time` 并把产物留在 `build/`；不得进入默认门禁或提交大语料。
