# 鸿蒙抓包链路验证

验证日期：2026-11-14。

## 验证范围和结果

本机执行鸿蒙 `VpnTunnel.ets`、`VpnSession.ets` 和 `VpnPacket.ets` 的实际代码，将设备 Socket/TUN API 适配到 Node TCP/UDP Socket。请求经过实际 Flutter `ProxyServer`、默认拦截器链、抓包事件监听器，返回数据重新编码为 TUN IP/TCP/UDP 包。HTTP/HTTPS 测试使用本机真实服务器，不依赖外网。

13 项集成测试通过：

| 场景 | 验证内容 |
| --- | --- |
| HTTP 原始目的端口 | Host 未携带端口时仍到达原始目的服务器 |
| HTTP GET | 请求、响应、抓包事件和历史记录回读 |
| HTTP POST | UTF-8 中文请求体和响应体完整 |
| 8 个并发 HTTP 会话 | 全部请求返回、捕获请求和响应数量一致 |
| HTTPS + SNI | 非 443 端口转发及受信任证书校验 |
| HTTPS IP 地址 | 无 SNI 时正确识别目的地址和端口 |
| 分片 TLS ClientHello | 每 2 字节分片后仍进入抓包链路 |
| Chunked 响应 | 客户端响应、捕获正文和历史记录完整 |
| Gzip 响应 | 客户端压缩数据、捕获解码和历史记录回读 |
| 关闭 HTTPS 解密 | HTTPS 透传成功，不产生解密后的 HTTP 记录 |
| 未信任 CA | 客户端拒绝证书，不发送 HTTP 请求 |
| DNS/UDP 回程 | 两个真实 DNS 查询、事务 ID、独立数据报和 A 记录 |
| 移动端实时展示 | 实际抓包事件进入鸿蒙平台的请求列表，显示响应状态 200 |

所有 TCP 回程包同时校验 IPv4/TCP 校验和和连续序列号。HTTP 历史记录检查 URL、正文及多值 Set-Cookie。

另外 16 项鸿蒙 VPN/文件导出回归测试、5 项鸿蒙菜单/排序测试通过，共 34 项代码测试。HarmonyOS ArkTS 编译、HAP 打包和签名通过。

新增边界用例覆盖 CONNECT 响应分片和剥离、403/502 拒绝、超长头部、TCP 乱序、重复数据、SYN 重传及纯 ACK 接收游标保护。

## 本次发现和修复

- 原始 TLS 直接进入代理时丢失目的 IP/端口。鸿蒙桥接层现在先建立 CONNECT 隧道，收到成功响应后再发送客户端数据；CONNECT 响应不写回应用的 TUN 流。
- TLS/HTTP 首包被分片时，原有协议判断会直接选择绕过抓包。现在保留待发送数据，等待足够的协议前缀；TLS 等待首个完整记录后再进入代理。
- HTTP Host 未包含非标准端口时也会丢失原始端口，现与 HTTPS 共用 CONNECT 传递目的地址。
- 乱序 TCP 数据原先会直接进入上游流，现只接受接收游标处的连续数据，并确认当前累计序号，让客户端重传缺失数据。
- 重复数据和纯 ACK 不再改变累计接收游标；SYN 重传返回缓存的同一 SYN-ACK，保留初始序列号和标志。

抓包链路修复仅涉及鸿蒙 VPN 桥接代码；没有修改共享代理核心或 Windows 进程识别代码。

## 复现命令

在配置了 HarmonyOS SDK、Flutter 依赖及 Node 的仓库根目录执行：

```powershell
node --test test/ohos_vpn_test.cjs
flutter test --no-pub test/ohos_capture_chain_test.dart test/widget_test.dart --reporter expanded
```

Node 测试使用 `ohos/local.properties` 中 SDK 自带的 TypeScript 编译器。Flutter 测试使用临时目录存放 CA、配置和历史文件；测试结束后删除该目录。

## 测试边界

按用户要求，仅执行代码级单元测试、本机 Socket 集成测试、Flutter widget 测试、静态分析和编译验证。不使用真机或模拟器，也不将设备测试列为后续必要步骤。测试替代了设备的 Socket/TUN 系统接口，覆盖其上下游业务代码；系统 VPN 授权、真实 TUN 文件描述符、设备路由/应用过滤、系统 CA 安装及第三方 App 行为不属于本轮测试范围。

代码测试未覆盖证书锁定 App、IPv6 和长时间运行稳定性。HTTP/2、WebSocket、SSE 的后续覆盖见下文。构建保留了 SDK/插件已有的弃用与异常处理提示；本机日志中还存在与鸿蒙无关的 Windows 进程识别错误，没有扩大修复范围。

## 文件功能适配

新增鸿蒙 `file_picker` 实现，在应用入口仅对鸿蒙注册，不改动 Android/iOS/桌面实现。

- 系统文档单选、多选及扩展名筛选；支持文件路径、XFile、字节与流读取。
- 将选中文档复制到应用持久目录，支持重写/映射规则后续读取；同名文件分开保存，复制失败关闭文件并清理未完成的导入。
- 接通现有 HAR、规则、脚本、收藏、P12/PFX 客户端证书、正文替换附件等调用标准文件选择器的入口。
- 启用原先禁用的 P12/PFX 根证书导入；规则导入等待配置保存完成后再报告成功。
- HAR、脚本、重写规则和普通文件通过系统保存器导出；批量请求文件合并为一个 ZIP，取消保存或空批次不报告成功。
- 证书导出显示成功或失败反馈；历史导出结束后释放临时请求缓存。

文件功能新增 16 项 Dart 测试和 5 项 ArkTS 桥接测试。包含实际规则导入界面、P12 密码对话框、二进制读取与导出、同名文档、多选、异常/取消、并发窗口保护、ZIP 内容解包核对，以及导入文件持久化。加上前述 34 项回归测试，合计 55 项代码测试。

新增测试命令：

```powershell
node --test test/ohos_file_picker_test.cjs test/ohos_vpn_test.cjs
flutter test --no-pub test/ohos_file_picker_test.dart test/ohos_capture_chain_test.dart test/widget_test.dart --reporter expanded
```

## 系统服务、脚本和编辑器适配

继续检查所有功能入口后，补充以下鸿蒙实现：

- `url_launcher` 接入系统浏览器/外部应用打开，并配置常用 URL scheme 查询。
- `share_plus` 接入系统分享，支持中文正文、URL、单/多文件、同名文件、结果/取消/异常。超过 128 KiB 的文字转为 UTF-8 附件，避免系统 IPC 大小限制；分享完成后保留接收方仍可能读取的缓存文件。
- 相机扫码使用系统 ScanKit；图片识码使用本地文档 URI，二维码工具与连接扫码共用适配入口。
- 应用黑白名单增加 Bundle ID 输入和重复检查，避免调用 Android 已安装应用插件。已添加的 Bundle ID 可显示、保存并传入 VPN 配置；不伪造鸿蒙系统无法提供的应用元数据。
- 脚本设备标识改为 SharedPreferences 中保存的安装级随机 ID，避免鸿蒙脚本上下文得到空标识。
- QuickJS 通过鸿蒙 NDK 编译，在鸿蒙选择 QuickJS 并加载自己的 `.so`。补齐 native bridge 缺少的 `jsSetMemoryLimit` 导出。
- CodeForge Rust 库交叉编译为鸿蒙 ARM64，入口显式加载该库，编辑器触控、补全和搜索面板按移动端处理。
- 断点窗口走移动端页面回调，避免鸿蒙错误调用桌面多窗口插件。
- Zstandard 通过鸿蒙 NDK 编译，接入现有有解压大小上限的流式 codec，放在 worker isolate 执行。
- 鸿蒙协议识别补充 HTTP/2 prior-knowledge 的 `PRI` 前言，保留分片等待逻辑。

测试区分两类证据：Flutter/FFI 运行测试在 Windows 主机执行；OHOS 的 ArkTS、C/C++ 和 Rust 通过交叉编译、HAP 打包及实际包内 ELF/导出符号/依赖检查验证。后者不等于执行了鸿蒙设备运行测试。

## 构建和回归命令

以下命令在 Windows 仓库根目录执行，Rust/Cargo 与 Node 应已在 PATH；其他机器调整 SDK 路径：

```powershell
$env:DEVECO_SDK_HOME = 'D:\Appdata\DevEco Studio\sdk'
flutter pub get
./ohos/build-native.ps1

# 编译 ArkTS、C/C++ 并打包签名；不安装、不启动应用。
$env:JAVA_HOME = 'D:\Appdata\DevEco Studio\jbr'
$env:PATH = "$env:JAVA_HOME\bin;$env:PATH"
Push-Location ohos
& 'D:\Appdata\DevEco Studio\tools\hvigor\bin\hvigorw.bat' --mode module -p product=default -p module=entry@default -p buildMode=debug assembleHap --no-daemon
Pop-Location

node --test test/ohos_vpn_test.cjs test/ohos_file_picker_test.cjs test/ohos_services_test.cjs
$env:PATH = "$PWD\third_party\flutter_js\windows\shared;$env:PATH"
# 用于主机 FFI 测试的 zstd DLL。其他环境指定自己的主机 zstd 动态库。
$env:AQUASCOPE_TEST_ZSTD_LIBRARY = 'C:\Program Files\Git\ucrt64\bin\libzstd.dll'
flutter test --no-pub test/ohos_capture_chain_test.dart test/ohos_file_picker_test.dart test/ohos_services_test.dart test/ohos_javascript_test.dart test/ohos_zstandard_test.dart test/ohos_device_test.dart test/widget_test.dart --reporter expanded
python test/ohos_native_build_test.py -v
```

原生编辑器构建使用 `--locked`，产物放在忽略的构建目录及 `ohos/entry/libs/arm64-v8a/`。
HAP 构建在缺少编辑器库时明确失败，避免生成缺失编辑器依赖的安装包。当前构建目标为 ARM64。

## 功能核对与边界

| 功能 | 适配与代码验证 |
| --- | --- |
| HTTP/HTTPS、DNS、并发、分片、证书校验 | 鸿蒙真实桥接代码 + 本机 Socket 整条链路 |
| HTTP/2 | 共享 codec/proxy 回归；鸿蒙 `PRI` 识别与分片桥接验证 |
| WebSocket、SSE | 共享解码/序列化回归；鸿蒙实时传输与 HAR 文本快照核对 |
| 重写、映射、Hosts、屏蔽、请求重放 | 复用共享 interceptor；重写、规则保存、重放回归 |
| JS 请求/响应处理、工具箱 | QuickJS factory/FFI 接入；Promise、中文、二进制数组、MD5、文件、真实 HTTP fetch、并发池回归 |
| 文本/JSON/XML/请求编辑 | CodeForge ARM64 库与 FFI 导出检查、触控/搜索适配；未在鸿蒙设备执行编辑器 |
| HAR、规则、证书、附件、ZIP | 系统文档选择/保存桥接和实际导入导出测试 |
| 外链、分享、二维码 | Dart 标准插件接口测试 + ArkTS 系统 API 边界测试 |
| 应用黑白名单 | Bundle ID 输入/配置；系统 VPN 路由效果不属于代码测试范围 |
| 根证书安装/信任、系统授权 | 保留鸿蒙安装说明；不自动宣称系统已信任 |
| 进程归属、任意已安装应用枚举 | 普通鸿蒙应用的系统能力受限；不生成虚假结果 |
| Android 画中画、桌面托盘/独立窗口 | 平台专属功能；鸿蒙隐藏未实现的画中画入口，避免调用不存在的原生通道 |

共享 HAR 格式保存 WebSocket/SSE 的响应文本快照，不保存完整双向帧元数据或二进制帧负载；现有对象 `toJson/fromJson` 的帧序列化是另一条路径。此限制不是鸿蒙专属问题，本次没有改变共享 HAR 格式。

扩大共享回归发现 3 个未修改的既有失败：`favorites_trim_test.dart` 的裁剪断言、`setup_script_test.dart` 在 Windows 调用不存在的 `chmod`、`search_controller_test.dart` 未初始化 Flutter binding。它们不属于鸿蒙专属修复范围；不得把这组扩大回归描述为全部通过。

## 上阶段验证结果

| 检查 | 结果 |
| --- | --- |
| 鸿蒙 VPN、文件与系统服务 ArkTS 代码测试 | 29 通过 |
| 鸿蒙专项 Flutter、主机 FFI、Socket、widget 测试 | 59 通过，无跳过 |
| 最新 HAP 内原生库架构/FFI 符号/依赖检查 | 5 通过 |
| 鸿蒙专项合计 | **93 通过** |
| 扩大共享功能回归（此前执行的一组） | 223 通过，3 个上述既有失败 |
| 本轮改动相关 Dart 静态分析 | 无 error/warning；保留 3 条既有 info 提示 |
| Rust 编辑器 ARM64 交叉编译 | 通过（rustc 1.100.0、FRB 2.12.0、锁定 Cargo 依赖） |
| ArkTS、QuickJS、zstd、HAP 打包与签名 | 通过 |

产物：`ohos/entry/build/default/outputs/default/entry-default-signed.hap`。
未安装产物，未启动实机或模拟器。系统授权、系统分享接收方、相机输入和实际应用路由仍属于系统边界，不能用主机测试结果替代或宣称已经验证。

## 剩余功能续适配：忽略域名与 VPN 状态

继续检查发现，鸿蒙虽然接收并保存了 `proxyPassDomains`，但只用目标 IP 匹配规则，因此域名忽略实际不起作用。本次仅修改鸿蒙桥接：

- 从 HTTP Host 或绝对形式请求目标中提取域名，支持头部跨 TCP 分片、大小写、末尾点和端口。
- 从 TLS ClientHello 提取 SNI，支持跨 TCP 分片及多个握手记录。解析依据 [RFC 6066 的 SNI 格式](https://www.rfc-editor.org/rfc/rfc6066.html#section-3) 和 [RFC 8446 的 ClientHello 格式](https://www.rfc-editor.org/rfc/rfc8446.html#section-4.1.2)。
- 有界检查初始头部/握手，畸形或过大的数据不会无限等待域名；完整 ClientHello 不含 SNI 时继续使用原目标 IP。
- 保留 IP、CIDR 与 `*.domain` 的匹配边界，修正通配符规则中正则字符未转义及无效 CIDR/IPv4 输入。
- 命中忽略规则时直连原目标；未命中时保留 CONNECT 抓包链路。真实 HTTP/HTTPS Socket 测试验证了这两条路径，以及绕过后仍校验源站证书。

另外修复了鸿蒙 VPN 启停状态提前显示成功的问题：

- 原生启动方法等待 TUN 真正创建；拒绝授权/创建失败向 Flutter 回传失败，确认阶段超过 30 秒会清理未完成的扩展。
- 启停使用代次标识；停止、新一轮启动及迟到的旧回调不会互相覆盖状态。
- Native 主动发送 `vpnStateChanged`，TUN 意外关闭时同步界面；进入前台时重新查询实际状态。
- Dart 侧忽略迟到的启动成功、查询和旧代次事件；停止失败而隧道仍运行时保留运行状态。
- 启停按钮等待结果并防止重复操作；界面销毁时解除状态监听，鸿蒙退出路径不再调用桌面窗口插件。
- 仅包含 Aquascope 自身的白名单会明确失败，避免过滤自身后意外向系统提交空白名单。

上述状态实现与事件通道仅在鸿蒙启用；共享代理核心、Android/iOS 原有原生调用保持原行为。

补充复现命令：

```powershell
node --test test/ohos_vpn_test.cjs test/ohos_vpn_lifecycle_test.cjs test/ohos_bypass_test.cjs test/ohos_file_picker_test.cjs test/ohos_services_test.cjs
flutter test --no-pub test/ohos_capture_chain_test.dart test/ohos_vpn_state_test.dart test/ohos_file_picker_test.dart test/ohos_services_test.dart test/ohos_javascript_test.dart test/ohos_zstandard_test.dart test/ohos_device_test.dart test/widget_test.dart --reporter expanded
```

边界仍然保留：HTTP/2 明文 prior-knowledge 的 authority 经过 HPACK 编码，本次不从中提取域名，但 IP/CIDR 忽略仍有效；TLS 域名匹配只使用可见 SNI。IPv6 TUN 数据包、鸿蒙画中画与受系统限制的进程归属未在本次实现；不将其描述为已支持。共享 HAR 和此前 3 项非鸿蒙专属失败也未扩大修改。

### 续适配验证结果

在上阶段 93 项专项测试基础上新增 30 项，最新整组结果为：

| 检查 | 结果 |
| --- | --- |
| ArkTS VPN、状态生命周期、域名忽略、文件和系统服务 | 45 通过 |
| Flutter、主机 FFI、Socket 整条链路与 widget | 73 通过，无跳过 |
| 最新 HAP 内 ARM64 原生库合同检查 | 5 通过 |
| 专项合计 | **123 通过** |
| 本轮改动相关 Dart 分析 | 无 error/warning；启动组件旧分支保留 1 条 async-context info |
| 最新 ArkTS 编译、HAP 打包和签名 | 通过 |

仍只执行代码测试、本机 Socket/FFI 测试和构建验证，没有使用实机或模拟器。原生生命周期测试替代 SDK 边界，验证确认、拒绝、取消、超时、状态广播和旧代次保护，不宣称已经执行系统 VPN 授权测试。

## 后续真机阶段

用户随后明确要求开始实机测试，阶段结果与实机发现的跨进程状态、TUN 重试、后台暂停和键盘布局修复见 [ohos-device-test.md](ohos-device-test.md)。上述“没有使用实机”仅描述此前代码测试阶段，不代表后续真机结果。

后续再次检查鸿蒙代码的连接竞态、报文解析和后台任务修复见 [ohos-code-fixes.md](ohos-code-fixes.md)，该轮验证范围与真机阶段分别记录。
