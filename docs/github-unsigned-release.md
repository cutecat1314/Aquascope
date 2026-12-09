# 未签名包的 GitHub 发布流程

## 为什么构建不在 GitHub 上跑

应用依赖 HarmonyOS 26.0.1 SDK（本机 `D:\Appdata\DevEco Studio\sdk`，约 6.9 GB，含 `hms`）和 DevEco 自带的
hvigor / Node / JDK，再加上 Windows 上的 CMake + Ninja 与 OHOS NDK 交叉编译。
这些组件既不在 GitHub 托管 runner 的镜像里，也没有可公开下载的官方地址（`repo.huaweicloud.com` 只提供
OpenHarmony 的 public SDK，版本对不上 `compatibleSdkVersion: 26.0.1`）。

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
