# iOS 1.7.0 OAuth / Linux 构建分支

这是用户维护的兼容分支，不是上游官方发行仓库。

- 上游：<https://github.com/ccch1mneyyy/dsh-Go>
- 版本基线：`v1.7.0` / `68de249c698b822de85e0f8b474db86b03e4193b`
- 移植提交来源：`843188cf41f6f13a72ee8044fd29ac04645e6901`
- 仓库：<https://github.com/leohenshuai/dsh-go-ios-oauth-linux>
- 分支：`ios-1.7.0`

## 功能

保留原版 ChatGPT/Codex、Claude 账号 OAuth 链路，并移植 GitHub Copilot、Kimi Code、OpenRouter、xAI、Gemini CLI、Antigravity 登录。官方 ChatGPT/SIWC 的原有平台限制仍保留。

Linux 按供体源码范围：iSH/Alpine、软件包安装说明、Node 稳定性设置和只读 mmap 兼容修复，不新增本机 PTY。插件 SDK、共享桥、运行时锁与后台语音保活保持原版实现。

具体改动和本地测试记录见 [移植说明](docs/ios-170-oauth-linux.md)。该说明记录的是源码交付时的状态，实际远程编译结果以本仓库 Actions 为准。

## 手动构建

1. 打开 [Actions](https://github.com/leohenshuai/dsh-go-ios-oauth-linux/actions/workflows/ios-170-oauth-linux.yml)。
2. 选择 **iOS 1.7.0 OAuth Linux IPA**，分支选 `ios-1.7.0`，运行工作流。
3. 成功后下载 artifact `dsh-go-1.7.0-oauth-linux-unsigned`。
4. 内含未签名 IPA 与 SHA256 校验文件；安装签名自行处理。

只有 `.github/workflows/ios-170-oauth-linux.yml` 可被 Actions 发现，且仅支持手动触发。上游工作流原文保存在 `docs/upstream-workflows/`，避免首次 push 同时触发 Android、鸿蒙和其他 iOS 构建。工作流只上传构建 artifact，不创建 Release。

真实账号浏览器授权、Linux 软件包执行和第三方插件兼容性，仍需新 IPA 真机验收；CI 成功不能代替这些验证。

## Attribution

Based on DSH Go by ccch1mneyyy. Original source, license and third-party notices are retained. This is a community-maintained iOS integration branch, not an official upstream release.
