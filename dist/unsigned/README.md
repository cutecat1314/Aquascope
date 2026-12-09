# dist/unsigned

这个目录由 `tool/publish_unsigned.ps1` 生成并提交，是 `Publish unsigned HAP` 工作流的唯一输入。

- `Aquascope-<version>-unsigned.hap`：本地 release 构建产出的未签名包
- `Aquascope-<version>-unsigned.hap.sha256`：校验和（`sha256sum -c` 格式）
- `manifest.json`：版本、SDK、大小、哈希、构建时间、源码提交
- `RELEASE_NOTES.md`：GitHub Release 正文

不要手工改这里的文件。重新发布请执行：

```powershell
pwsh -NoProfile -ExecutionPolicy Bypass -File tool/publish_unsigned.ps1
```

只更新产物不推送时加 `-SkipPush`；复用已有 HAP 时加 `-SkipBuild`。
