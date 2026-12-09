# 鸿蒙实机冒烟（2026-12-08 晚）

本轮在已连接的 ARM64 鸿蒙手机上做全链路冒烟。设备：`SGT-AL10`（Mate 80 Pro Max），HarmonyOS 7.0.0.130，API 26，USB 连接，未使用模拟器。

被测产物：`ohos/entry/build/default/outputs/default/entry-default-signed.hap`，release 模式，bundle `com.aquascope.app`，versionCode 1000000，SHA-256 `310882323c1391c6d20b6dc207451d5d1b7d4402526a48e19503f3415f255aa8`。包内 4 个 arm64-v8a 原生库（`libaquascope_core.so` 等）齐全。

因为 bundleName 从 `com.example.proxypin` 改为 `com.aquascope.app`，新包作为独立应用安装，旧包及其数据未删除，两者并存。

## 结果

| 用例 | 实测 | 结论 |
| --- | --- | --- |
| 签名 HAP 安装 | `hdc install -r` 成功，未卸载旧包 | 通过 |
| 冷启动 | 首页正常：标题「观澜」、状态「已停止」、代理端口 9099、空列表提示 | 通过 |
| 首次启动 VPN 授权 | 系统弹「是否允许使用 VPN」，允许后扩展启动 | 通过 |
| VPN 启动（干净状态） | `vpn-tun` 建立，地址 10.0.0.2/32，状态切「运行中」，按钮变「停止抓包」 | 通过 |
| VPN 启动（残留状态） | 首次 `create` 返回 `2200003 System internal error`，自动重试一次也失败；彻底停止另一个实例后重试成功 | 缺陷（见下） |
| TUN 抓包 | 浏览器经隧道产生的请求出现在列表，状态栏显示「观澜」VPN 标识，`vpn-tun` 收发包计数增长 | 通过 |
| 请求详情 | 头部、正文、HEX/TEXT 切换正常，能看到 `Server: cloudflare`、`Date`、`Content-Length` 等真实响应头 | 通过 |
| 请求操作菜单 | 「查看详情 / 请求重放 / 编辑·重发 / 复制 URL / 添加收藏」正常弹出 | 通过 |
| IP 直连（无 DNS） | `http://1.1.1.1/` 返回 301，167 B，响应头完整入库 | 通过 |
| 域名请求 | `http://neverssl.com/`、`http://one.one.one.one/` 均 502，正文 `connect_timeout` | 缺陷（见下） |
| HTTPS 拦截 | 浏览器侧日志 `vpnEnabled:1`、`issuers:/CN=Aquascope Root CA`、`CERTIFICATE_VERIFY_FAILED` | 拦截生效，但手机未信任 CA，浏览器拒绝 |
| 停止抓包 | 状态回「已停止」，`vpn-tun` 消失，设备网络恢复正常 | 通过 |
| 强杀重启后数据 | `aa force-stop` 后重开，「最近请求 0 条 / 共 0 条」，`完整记录` 页也为空 | 未持久化，需确认是否设计如此 |

## 缺陷一：域名请求全部超时，IP 直连正常

同一台设备、同一个 VPN 会话内：

- `GET http://1.1.1.1/` → 301，167 B，正常。
- `GET http://one.one.one.one/`（同一 IP 的域名）→ 502，正文 `connect_timeout`。
- `GET http://neverssl.com/` → 502，正文 `connect_timeout`。

因此代理上游链路本身是通的，失败点隔离在**代理进程自己的域名解析**：VPN 生效后代理侧 DNS 查不到结果。用设备上 13:56 的旧包（`com.example.proxypin`）复现同样现象，说明不是本轮代码改动引入的回归。

`hilog` 中浏览器侧网络栈记录也印证了这一点：`dnsStatus:1`、`tryDns:223.5.5.5`，随后 `tcpConnE:115`、`sslConnE:2`，即 DNS 阶段就已经失败。

下一步应排查代理进程的 DNS 是否被自己的隧道捕获（`VpnConfig.blockedApplications` 在 API 26 上是否仍生效），以及 UDP/53 是否被正确代理。

## 缺陷二：VPN 创建偶发 2200003

新包与旧包都出现过：`vpn create` 首次返回 `2200003 System internal error`，代码按设计清理后重试一次。旧包在重试时约 23 秒后成功（`vpn started, tun fd: 32`），新包两次都在 43 毫秒内失败。把设备上另一个残留 VPN 实例彻底停止后，新包首次即成功。

系统侧日志显示 `SetUpVpn` → `SetUp virtual network` → `CreateVpnConnection successfully`，说明系统其实建起来了，随后被应用侧判定失败并销毁。怀疑与残留的 `vpn-tun` 设备或上一个会话未清理干净有关，重试时复用了同一个 `VpnConnection` 对象。

## 观察：TUN 读取空转

14 分钟日志里 `file_api` 报 `Failed to read file for -11`（EAGAIN）共 36088 行，约每秒 43 条。功能上不影响抓包，但日志量与唤醒频率都偏高，建议在非阻塞读上做退避而不是固定 10ms 轮询。

## 证据

保存在被忽略的 `build/device-test/smoke-20261208/`：

- `s1-launch.jpeg` ~ `s6-clean-start.jpeg`：启动、授权、VPN 启动过程。
- `new-*.jpeg`、`old-*.jpeg`：新包与旧包对照截图。
- `browser-http.jpeg`、`browser-http2.jpeg`：浏览器经 TUN 访问。
- `detail-body2.jpeg`（`connect_timeout`）、`dns-proof.jpeg`（域名 502 与 IP 301 同屏）、`history.jpeg`（重启后空历史）。
- `hilog-evidence.txt`：过滤后的 VPN / netmanager 日志；`file_api_eagain_count.txt` 记录空转条数。
- `layout.json`、`old-layout.json`：控件树坐标。

日志含设备真实地址，已做裁剪，不提交、不公开。

## 收尾状态

停止抓包后 `vpn-tun` 已消失，USB 端口转发 `19099→9099` 已移除（`fport ls` 为空），日志采集进程已结束。应用停留在「观澜」列表页，处于停止状态；旧包 `com.example.proxypin` 保留未动。
