# 鸿蒙适配代码续查与修复

本轮限定在鸿蒙 ArkTS VPN 实现、后台任务和对应测试，没有修改 Android、iOS、桌面或共享代理核心。保留工作区此前已有修改。

## 问题与修复

### 旧连接回调干扰新连接

TCP 五元组被复用时，旧连接的 connect/send Promise 或已经排队的 message 回调可能迟到。原先 `closeSession` 直接按 key 删除，会把同 key 的新连接一并删掉；旧 CONNECT 发送失败还可能给新连接注入 RST。

现在按会话对象身份删除映射，清理旧 socket 时保留新会话。TCP/UDP 的异步连接、消息、发送完成、失败及重试入口均校验当前会话归属，旧回调不再注入数据、清除新 UDP 发送锁或删除新会话。

### 报文长度及 TCP 选项解析

- IPv4 校验 IHL、总长度与实际收到的字节数，截断或不合法的头部不再进入传输层解析。
- 按 IPv4/UDP 声明的长度限制读取范围，尾部填充不会混入上游数据。
- TCP data offset 小于 5、UDP 长度小于头部或超过报文范围时拒绝解析。
- TCP 未知选项的长度为 0 时，旧循环无法前进，可能卡死 VPN 进程。现在统一检查选项长度与边界，校验已知选项长度，END 后按填充处理，合法未知扩展按长度跳过。零长度选项的回归用例在独立进程中运行并设置超时，避免回归时卡住整套测试。
- IPv4 分片不再误按独立 TCP/UDP 报文解析。当前仍未实现分片重组，处理方式是丢弃，不宣称支持分片流量。
- 保留零字节 UDP 数据报及其队列边界，不再静默丢弃空数据报。

### 后台任务与 VPN 销毁竞态

- 后台启动、停止串行执行，启动尚未完成时收到停止也会释放随后创建的任务。
- 停止失败保留可重试状态；移除监听失败不会阻断原生任务释放或系统取消处理。
- 每次后台任务使用独立监听身份，旧任务排队的取消回调不能取消新任务；主动停止产生的通知也不会被误判为系统取消。
- 系统取消时保存请求代次与 VPN token，排队清理不会覆盖之后发起的新启动。
- EntryAbility 销毁时先使待完成启动失效，再停止 VPN 和后台任务，避免 Flutter 代理已销毁后继续创建隧道。

## 验证范围

> 说明：本节的命令是当轮快照。`ohos_vpn_lifecycle_test.cjs`、`ohos_file_picker_test.cjs`、`ohos_services_test.cjs` 断言的是原生迁移前的 MethodChannel 接口，现已归档到 `test/legacy/`；当前门禁见 `docs/ohos-vpn-startup-and-test-gate.md`。

新增 18 个回归用例。初始连接与报文用例 9 项均能在修复前复现失败；后台竞态和销毁路径也进行了修复前后对照。完整验证命令：

```powershell
node --test test/ohos_background_test.cjs test/ohos_vpn_ipc_test.cjs test/ohos_vpn_lifecycle_test.cjs test/ohos_vpn_test.cjs test/ohos_bypass_test.cjs test/ohos_file_picker_test.cjs test/ohos_services_test.cjs test/ohos_vpn_regression_test.cjs
flutter test --no-pub test/ohos_capture_chain_test.dart test/ohos_vpn_state_test.dart --reporter expanded
python test/ohos_native_build_test.py
```

最终结果：ArkTS 75 项通过，Flutter 状态及真实 Socket 链路 30 项通过，最新签名 HAP 原生库合同检查 5 项通过，本轮合计 110 项通过。ArkTS 编译、HAP 打包与签名成功，产物为 `ohos/entry/build/default/outputs/default/entry-default-signed.hap`。

链路测试仍会输出已有的主机进程端口查询日志，但测试没有失败；此前扩大共享回归的 3 个既有失败没有在本轮扩大修改或宣称修复。

本轮只做代码、主机真实 Socket 与构建验证，没有安装到手机或新增实机测试。此前真机结果见 [ohos-device-test.md](ohos-device-test.md)，其中后台任务长期策略、浏览器 CA 信任与完整 TUN 链路的待验收项仍保留。

用户随后要求实机验证，最新修复版的安装、后台代理测试及受手动 VPN 切换中断的持续运行记录见 [ohos-device-verification.md](ohos-device-verification.md)。
