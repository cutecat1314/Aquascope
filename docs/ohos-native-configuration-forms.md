# 移除高级 JSON 配置入口

日期：2026-11-16。

继续在线参考原项目移动端 [上游代理](https://github.com/wanghongenpin/aquascope/blob/main/lib/ui/mobile/setting/proxy.dart)、[映射](https://github.com/wanghongenpin/aquascope/blob/main/lib/ui/mobile/setting/request_map.dart)、[重写](https://github.com/wanghongenpin/aquascope/blob/main/lib/ui/mobile/setting/request_rewrite.dart)、[加解密](https://github.com/wanghongenpin/aquascope/blob/main/lib/ui/mobile/setting/request_crypto.dart)、[环境变量](https://github.com/wanghongenpin/aquascope/blob/main/lib/ui/mobile/setting/environment.dart)及 [弱网](https://github.com/wanghongenpin/aquascope/blob/main/lib/ui/mobile/setting/weak_network.dart) 页面。原项目采用明确字段、选择器、开关和条目列表；本轮参考其交互，再按现有 C++ 实际读取的字段实现 ArkTS 表单。未恢复跨平台源码或工具链。

`NativeDocumentForm` 已移除“高级 JSON”切换与整份配置源码编辑；无效结构会报错并禁止保存，不会回退到 JSON 输入框。脚本依旧使用代码编辑器，JSON 格式化工具与请求正文编辑属于内容工具，保留原用途。

| 配置 | 原生控件 |
| --- | --- |
| 上游代理 | 启用、抓取代理流量、主机、端口、用户名、密码；密码输入遮罩；启用时校验地址和端口 |
| HTTPS 域名与应用过滤 | 名单开关、每行一个匹配域名或应用包名 |
| 映射 | 本地/脚本类型、状态码、可增删头部、正文格式、正文文件路径和脚本 |
| 重写 | 请求/响应类型、方法、操作列表；操作增删与上下移动；匹配、替换、状态、头部、正文等内容 |
| 加解密 | URL、字段、密钥/IV、模式、填充、密钥长度与 IV 来源/前缀长度 |
| 环境与脚本 | 变量启用、键、值及增删排序；每行一个脚本 URL；保留脚本代码编辑 |
| 弱网 | 延迟、带宽、0–1 失败率，数字及范围校验 |
| 偏好、客户端证书条目、上报和远程条目 | 选择器、开关、字段和条目列表；客户端证书 ID 继续对应现有导入文件，不在本轮新增证书文件导入流程 |
| 关键词高亮设置 | 启用开关、关键词与颜色条目；保留旧偏好 JSON 字符串编码及颜色数值类型 |

表单只改动指定字段，保留未知字段和 sidecar 引用。兼容旧重写项直接存储值的布局；HTTP 头部字典的多值数组保持数组；变量/重写项顺序不变，移动操作显式调整顺序。上报文件仍为顶层数组，不强制转换为对象。无法识别的非空集合结构会报错，避免新增条目时覆盖旧内容。

规则和配置的导入/导出也改为系统文档选择器：导入 JSON/CNF 后交给原生编辑器校验并持久化，导出把 UTF-8 文件保存到所选目录，不在设置页显示配置源码。取消不会报告已保存，导入的临时副本在成功与失败时均清理。保留原有导入/导出数据格式，未增加 C++ 公共方法。

验证：`tool/ci_native.ps1`，最终日志 `build/forms-ci-device-final.log`。C++ 62/62、ArkTS 48/48、兼容样例 26/26，Debug/Release 构建及每包 7 项检查全部通过，审计 blocking=0。新增回归覆盖嵌套代理认证、空上游配置、头部重名/改名/多值、旧重写值布局、增删与顺序、通配符、变量和密钥数值类型、失败率边界、顶层数组、旧高亮偏好编码、导入文件字段映射、无效文件拒绝、取消清理与 UTF-8 导出。构建产物检查要求新的表单 schema 与本地化标签进入 HAP。既有设备验收 unverified=11 不变，本轮不扩大为完整协议验收。

用户解锁后，设备 `5MT0226331013880` 完成 21 项实机检查，证据 `build/ui-forms-device/result.json`。新增禁用映射规则，添加/改名头部、输入头部值及正文，保存并重新打开核对；新增禁用重写规则，添加操作、填写键值，保存并重新打开核对。两条临时规则均已删除。

上游代理草稿：启用但未填主机/端口时保存被禁用；填写完整后保存恢复可用；密码显示为掩码。放弃草稿后，网络配置文件哈希与测试前一致。导出空映射规则集至 Download 的 `aquascope-map.json`，再经文件选择器导入，规则集保持空且未启用；再次导入时取消也正常，临时导入目录为空。

实机另发现空请求方法误显示“跟随系统”，已改为“全部方法”；修复后再次通过完整门禁并覆盖安装，手机已核对最终文案。最终保持抓包停止；没有更换 CA 或 VPN。其他表单的全部参数和边界由代码测试覆盖，未宣称每一项均已在手机上逐一操作。
