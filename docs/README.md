# 文档索引

## 开发入口

- [路线图与发布决策（2026-12-19，已选路线 A）](ROADMAP-20261219.md)
- [鸿蒙构建与完整门禁](../README_OHOS.md)
- [代码结构与修改入口](project-structure.md)
- [原生依赖与可复现构建清单](native-dependencies.md)
- [测试入口](../test/README.md)
- [工程约束](../AGENTS.md)

## 当前界面与功能调整

- [原生 UI 检查总览](ohos-native-ui-review.md)
- [历史记录与时间名称](ohos-history-ui.md)
- [关于页与配置入口去重](ohos-about-config-cleanup.md)
- [原生配置表单](ohos-native-configuration-forms.md)
- [证书生成、导入、导出](ohos-certificate-repair.md)
- [原项目二级布局对照](ohos-secondary-ui-reference.md)

## 验证与阶段记录

- [MCP 工具契约与客户端语义（expected_revision / target_index / platform_state_unconfirmed）](../SKILL.md)
- [规则语义判定（R10 P2：redirect no-op / revision 粒度 / 索引与并发）](ohos-rule-semantics-p2.md)
- [稳定 rule id 评估与迁移方案（R11 B3：id 生成 / 迁移回滚 / schema 与 expected_revision 影响 / 分期）](ohos-rule-identity-b3.md)
- [Surge 规则与插件模块兼容层（R12：数据契约 / 匹配语义 / 章节矩阵 / 脚本 API / MCP 与边界）](ohos-surge-compat.md)
- [Surge 正则 ReDoS 风险评估（R17：触发面 / 现有上限 / 威胁模型 / 缓解选项，只评估不改语义）](ohos-surge-redos-assessment.md)
- [抓包链路代码验证](ohos-capture-chain-test.md)
- [出站访问策略与 SSRF 防护](ohos-outbound-egress-policy.md)
- [上游 h2 协商与 h2c CONNECT 边界](ohos-upstream-h2.md)
- [性能基线与回归阈值](ohos-performance-baseline.md)
- [协议解析健壮性与 sanitizer](ohos-parser-hardening.md)
- [API 兼容性分析（API 20–26）](ohos-api-compatibility.md)
- [安装与运行覆盖（API 26 各机型）](ohos-install-coverage.md)
- [自托管 Windows 门禁工作流](ohos-ci-gate.md)
- [高级表单覆盖与本地化收尾](ohos-native-form-coverage.md)
- [宿主隧道链路验证与构建门禁恢复](ohos-native-vpn-chain.md)
- [设备验证](ohos-device-verification.md)
- [设备验收矩阵与验收入口](ohos-device-acceptance-matrix.md)
- [mihomo P0 entry 集成与构建验证](../mihomo/docs/P0-ENTRY-INTEGRATION.md)
- [mihomo P5 MCP Server（stdio）](P5-MCP-20261217.md)
- [mihomo 任务书 P0–P5 完成度矩阵](../mihomo/docs/TASK-BOOK-STATUS.md)
- [五栏 UI 对齐与分阶段真机记录（2026-12-19）](../mihomo/docs/UI-ALIGN-20261219.md)
- [mihomo 交付与使用指南](../mihomo/docs/DELIVERY-GUIDE-20261217.md)
- [mihomo 安全门槛 9 条核对](../mihomo/docs/SECURITY-GATES-20261217.md)
- [mihomo 已知问题与平台限制](../mihomo/docs/KNOWN-ISSUES-20261217.md)
- [mihomo MITM 抓包与报文改写方案](../mihomo/docs/MITM-PLAN.md)
- [MITM 续作交接与验收契约（2026-12-19）](PROMPT-MITM-CONTINUE-20261219.md)
- [发布提案（R16：版本与产物边界）](ohos-release-proposal-r16.md)
- [推送决策（R16：为什么本轮不推送）](ohos-push-decision-r16.md)
- [原生 UI 迁移](ohos-native-ui-migration.md)
- [可跟踪的门禁与审计证据索引](ohos-tracked-verification-evidence.md)（原 `.codeartsdoer` 报告仅为本机证据，不随仓库分发）

各报告只说明该阶段执行过的检查，历史计数和边界不会被后续文档覆盖。最新门禁以本次构建日志和功能审计为准，实机结果单独列出。

## 原项目资料

- [中文产品介绍存档](archive/original-readme-zh.md)
- [英文产品介绍存档](archive/original-readme-en.md)
