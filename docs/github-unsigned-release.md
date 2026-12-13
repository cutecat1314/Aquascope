# 未签名包的 GitHub 发布流程

## 为什么构建不在 GitHub 上跑

应用依赖 HarmonyOS 26.0.0 Release SDK（本机 `D:\DevEco Studio\sdk`，DevEco Studio 26.0.0 Release 自带，含 `hms`）和 DevEco 自带的
hvigor / Node / JDK，再加上 Windows 上的 CMake + Ninja 与 OHOS NDK 交叉编译。
这些组件既不在 GitHub 托管 runner 的镜像里，也没有可公开下载的官方地址（`repo.huaweicloud.com` 只提供
OpenHarmony 的 public SDK，缺少 `hms`，不能编译本工程的 `@kit.ScanKit` / `@kit.ShareKit`）。当前产品最低版本为 `compatibleSdkVersion: 6.0.0(20)`；目标基线为 API 26.0.0。

所以分工是：

- **本机**：`tool/publish_unsigned.ps1` 调 `tool/build_ohos_native.ps1 -Mode FullHap -Configuration Release`
  产出 `entry-default-unsigned.hap`，连同校验和、manifest、Release 正文写入 `dist/unsigned/`，提交并打 tag。
- **GitHub Actions**（`.github/workflows/publish-unsigned.yml`）：tag 推送后复核哈希与包结构，创建 Release
  并上传 HAP，同时留一份 90 天的 workflow artifact。

## 一次性准备

1. 在 GitHub 上新建私有仓库（例如 `Aquascope`），不要勾选初始化 README。
2. 本机添加远端并首次推送（会触发一次浏览器授权，之后凭据由 Git Credential Manager 保管）：

   ```bash
   git remote add origin https://github.com/<owner>/Aquascope.git
   git push -u origin master
   ```

3. 确认仓库 Settings → Actions → General 允许工作流运行，并且 Workflow permissions 允许
   `Read and write permissions`（工作流里已声明 `permissions: contents: write`，一般无需改动）。

## 每次发版

```powershell
# 完整构建 + 提交 + 打 tag + 推送，随后工作流自动发布
pwsh -NoProfile -ExecutionPolicy Bypass -File tool/publish_unsigned.ps1

# 只重新打包已有的 release 产物
pwsh -NoProfile -ExecutionPolicy Bypass -File tool/publish_unsigned.ps1 -SkipBuild

# 本地准备好但不推送（不产生 Release）
pwsh -NoProfile -ExecutionPolicy Bypass -File tool/publish_unsigned.ps1 -SkipPush
```

版本号取自 `ohos/AppScope/app.json5` 的 `versionName`，可用 `-Version 1.2.0` 覆盖。
tag 直接等于 `versionName`（例如 `1.0.0`，不带 `v` 前缀），与应用“关于”页显示的版本一致；已存在时会报错，确需复用加 `-AllowExistingTag`。

## 重新发布某个 tag

仓库 Actions 页面选择 `Publish unsigned HAP` → Run workflow，填入已存在的 tag（如 `1.0.0`）。
工作流会 checkout 该 tag 的 `dist/unsigned/`，复核后更新对应 Release。

## 签名材料

`.gitignore` 已忽略 `.sign/`、`**/.sign/` 与 `ohos/build-profile.json5`，签名私钥与本地签名配置不会进仓库。
未签名包安装前需要你自己签名（DevEco 自动签名或 `hap-sign-tool sign-app`）。

## 注意

`dist/unsigned/` 里的 HAP 会随每次发版进入 git 历史（约 9 MB/次）。如果以后发版频繁，可以改成
每次发布会话把产物上传到对象存储，工作流只下载并发布，仓库里仅保留 `manifest.json`。

## 仓库瘦身方案对比（2026-12-11，尚未执行）

直接 `git rm --cached` **不可行**：`publish-unsigned.yml` 会 checkout 标签并要求 `dist/unsigned/manifest.json` 指向的 HAP 实际存在，否则在 `artifact not found` 处失败；`tool/publish_unsigned.ps1` 也仍会把 HAP 复制进该目录并提交。

| 方案 | 改动面 | 优点 | 代价/风险 |
| --- | --- | --- | --- |
| A. Git LFS | `.gitattributes` 增加 `dist/unsigned/*.hap filter=lfs`；workflow checkout 增加 `lfs: true`；本机安装 Git LFS 后重新规范化当前 HAP | 发布脚本与标签结构基本不变；新标签只存指针；校验仍针对真实 HAP | 旧历史中的二进制不会消失；GitHub LFS 有存储/流量配额；未装 LFS 的克隆需要明确失败；本机当前**未安装** `git-lfs` |
| B. 自托管 runner 现场构建 | 新增/改造发布 workflow，在已有 Windows+DevEco runner 上构建 unsigned HAP，再校验并发布；`publish_unsigned.ps1` 不再提交 HAP | 仓库只留 manifest/说明，无 LFS 配额；产物与构建输入可追溯 | 需要独立的“无签名配置”构建环境，不能复用会读取本机签名材料的门禁步骤；发布链路改动最大，需临时标签演练；runner 离线会阻塞发布 |
| C. 保持现状 | 无 | 零迁移风险，离线标签自包含 | 每次发版约 +9.8 MB 历史；克隆与备份持续增长 |

**建议**：发版频率低且已有 LFS 配额时选 A；若自托管 Windows runner 已稳定承担门禁并能隔离签名配置，选 B。未获明确批准前不执行迁移、不改 `publish-unsigned.yml`、不改写历史。

**2026-12-11 决定**：用户选择“暂保持现状”（方案 C）。因此本轮不安装/配置 LFS、不改造自托管发布、不取消跟踪 HAP；后续若重新考虑，再按 A/B 的批准与验证流程执行。

方案 A 的验证清单（批准后执行）：在临时克隆确认 `git lfs pull` 得到的 HAP SHA-256 与 manifest 一致；用临时标签运行发布 workflow 的校验步骤；确认上传集合仍为 HAP、`.sha256`、`manifest.json`，tag 规则和“拒绝已签名包”不变。方案 B 则先验证无签名构建确实不读取 `.sign/**`/`ohos/build-profile.json5`，并比较包内 4 个原生库与现有产物结构。

## R4 量化与可执行执行单（2026-12-11，未执行迁移）

**状态：等批准（方案 A/B 均未批准）；当前继续 C。** 本轮只测量当前仓库，不安装 LFS、不改 workflow、不取消跟踪、不改写历史。

实测（`git count-objects -vH`，工作区 `master`）：

| 项 | 值 |
| --- | --- |
| loose objects | 187 个，4.68 MiB |
| packs | 2 个，2.68 MiB |
| `dist/unsigned` 历史唯一 blob | 11 个，合计 9,857,218 字节（9.40 MiB，未压缩） |
| 触及 `dist/unsigned` 的提交 | 5 |
| tag | `1.0.0` 一个 |
| `git-lfs` | 未安装（`Get-Command git-lfs` 为空） |

口径：当前只有一个 HAP 版本，无法从历史拟合可靠的“每 tag 增长率”。按**每次发版新增约 9–10 MB 未压缩 blob**估算：N 个版本约 `N × 9.4 MiB` 历史对象（zip 已压缩，git 再压缩收益很小）；LFS 存储与下载流量按“保留的 HAP 版本数 × 实际 HAP 大小 + 克隆/检出次数 × 检出大小”估算，不预设 GitHub 套餐额度。浅克隆 `--depth 1` 只取当前标签快照，不能消除当前 HAP 的工作区体积，但可避免拉取全部历史 blob；完整克隆随版本数线性增长。

### 执行单 A：Git LFS（需明确批准）

前置：用户批准安装 Git LFS、改写**临时克隆**历史并在成功后另行批准替换远端；确认 LFS 配额/流量可接受。

```powershell
# 1) 只在临时目录克隆，绝不先动当前工作区
git clone --no-local <repo> $env:TEMP/aquascope-lfs-drill
Set-Location $env:TEMP/aquascope-lfs-drill
git lfs install
git lfs track "dist/unsigned/*.hap"
# 2) 演练范围固定为 dist/unsigned 的 HAP；先 dry-run/查看帮助，再执行 migrate
git lfs migrate import --include="dist/unsigned/*.hap" --everything
git lfs ls-files
# 3) 校验真实 HAP，而不是 LFS 指针
git checkout 1.0.0
git lfs pull
Get-FileHash dist/unsigned/*.hap -Algorithm SHA256
# 与 dist/unsigned/*.hap.sha256 和 manifest.json 对照
# 4) 临时标签 + 临时远端验证发布 workflow；不得直接覆盖 1.0.0
git tag lfs-drill-<timestamp>
```

影响面：`.gitattributes` 新增 filter；历史中 HAP blob 被重写；所有克隆需要 LFS（未安装时 checkout 得到指针，发布校验必须显式失败而不是把指针当 HAP）；`publish-unsigned.yml` 的 checkout 需要 `lfs: true`（**本项未获批准，本轮不改**）。回滚：放弃临时克隆与临时远端分支/标签；若已强推远端，必须在批准前准备镜像备份与原 ref 恢复命令。验收证据：`git lfs ls-files`、真实 HAP 哈希、临时标签 workflow URL、回滚演练记录。

### 执行单 B：自托管 runner 无签名构建（需 runner + 批准）

前置：按提示词 7 注册 `self-hosted,windows,x64,aquascope`；使用专用运行账户与独立工作目录；fork PR 不可运行发布任务；签名材料对该 job 不可见。

```powershell
# 在隔离 worktree/克隆中，先证明没有签名配置也能构建
Remove-Item Env:STORE_PASSWORD,Env:KEY_PASSWORD,Env:SIGNING_* -ErrorAction SilentlyContinue
# 不读取 ohos/build-profile.json5；不创建 .sign/**；不复制 local.properties
$env:DEVECO_SDK_HOME = 'D:\DevEco Studio\sdk'
powershell -NoProfile -ExecutionPolicy Bypass -File tool/build_openssl_ohos.ps1 -PrepareOnly
powershell -NoProfile -ExecutionPolicy Bypass -File tool/build_ohos_native.ps1 -Mode FullHap -Configuration Release
python tool/artifact_hashes.py --configuration Release --sdk-root $env:DEVECO_SDK_HOME
powershell -NoProfile -ExecutionPolicy Bypass -File tool/check_hap_contents.ps1 -Hap <hap> -ExpectNativeOnly
```

比对：HAP 内 `libs/arm64-v8a/` 四个 `.so` 与 `module.json` 的 `minAPIVersion/targetAPIVersion/compileSdkVersion/apiReleaseType`；结构检查必须继续拒绝 Flutter/Dart 与非 native 产物。构建机离线时：若 `build/deps-cache` 无固定 SHA-256 的 OpenSSL 归档且已有 OpenSSL 构建产物，发布直接 blocked，不得静默联网或改用未校验归档。回滚：恢复 `publish-unsigned.yml` 上一版本与 `publish_unsigned.ps1` 的提交 HAP 流程；保留旧标签和 `dist/` 不动。

### 重新评估 C 的触发条件

- 发布频率使完整克隆/备份明显超过团队可接受阈值（建议先记录当前基线，再以“连续 3 个月的版本数 × 9.4 MiB”评估）；
- 远端 LFS 存储或流量接近组织配额，或外部协作者未安装 LFS 导致发布/校验失败增多；
- 自托管 runner 已稳定通过完整 Native gate，并且无签名隔离演练成功。

满足任一条时再由用户选择 A 或 B；在此之前继续 C。
