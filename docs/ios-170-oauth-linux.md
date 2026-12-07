# DSH Go 1.7.0：OAuth 与 Linux 功能移植

## 基线与交付状态

- 基础仓库：<https://github.com/ccch1mneyyy/dsh-Go>。
- 精确基线：`v1.7.0`，提交 `68de249c698b822de85e0f8b474db86b03e4193b`。
- 文件一：内部版本 `1.7.0`、构建号 `1`，Bundle ID 为 `io.github.ccch1mneyyy.dshgo`。
- 文件一 SHA256：`3780c12fb1f50ce2649765a295e1e54c17a4b629519177cc56f640107fc3a463`，与 GitHub 官方发行资产 digest 完全一致。
- 文件二来源：用户提供的 `dsh-Go-latest-06112354_1_1.zip`。
- 用户已确认：以附件的 **1.7.0** 为基线；Linux 范围按文件二，不额外开发 PTY。
- 本次交付是修改后的源码，不是新编译的 IPA。原始两个附件均未修改；未推送 GitHub、未触发远程构建、未发布。

## 文件一怎样从源码变成 IPA

最新版主分支不是 1.7.0 的精确基线。核查时最新版为 `792d6aea7b0ba26363efb38f715edd7f038dc987`，较该 tag 多 66 个提交，因此没有将最新版整体覆盖到基线。

原版实现与构建依据：

1. Flutter/Dart 提供界面、状态与客户端；iOS Swift 宿主管理引擎和系统功能。
2. `tooling/ios/prepare-engine.sh` 根据锁定输入准备共享 DSH 运行时，组合后由 `specialize-runtime.py` 做 iOS 特化，生成 `app/ios/Engine/runtime.zip`，并准备 NodeMobile。
3. `embed-engine.sh` 构建/嵌入 Node 宿主、原生 addon、`DshGuest.framework` 与 `DshGuestBridge.framework`，把运行时和手机工具资源放进 App。
4. `tooling/ios/build.sh --release --no-codesign` 包装 Flutter iOS Release 构建。
5. 官方 `.github/workflows/ios-compile.yml` 提供 macOS 构建流程；`tooling/ios/check-archive.sh` 使用 Xcode archive，检查产物后把 `Runner.app` 放进 `Payload`，生成未签名 IPA。

这能解释源码与附件的构建关系；没有声称重新构建必然产生逐字节相同的 IPA。

## 本次移植

### OAuth

- 在 iOS 本机引擎中打包并注入独立的 `dsh-app-auth` 宿主插件。
- 保留原版 ChatGPT/Codex、Claude 链路；接入文件二的 GitHub Copilot、Kimi Code、OpenRouter、xAI、Gemini CLI、Antigravity。
- Google provider 目录在恢复模型配置之前注入，模型目录与授权 flow 使用原有引擎注册机制，避免重复注册。
- 同步订阅枚举、显示标签、登录入口及不支持额度查询的处理。
- 手机工具初始化失败时不会连带移除 OAuth 插件；宿主 overlay 只写入一次。
- 保留原版官方 ChatGPT/SIWC 的平台门控，没有把 Android 专属安全存储伪装成 iOS 已支持。

### Linux：按文件二范围

- 保留 1.7.0 已有的 iSH/Alpine 安装、启动、暂停恢复与卸载链路。
- 移植 Linux 工具链说明与复制安装命令入口；Git、Python、curl 需要在 Linux 内安装，不伪称已预装。
- 安装命令：`apk add --no-cache git python3 curl ca-certificates`。
- 安装修改持久系统盘，同次 bash 工具调用必须填写 `linux_root_write` 原因并取得单次授权。
- 移植 guest Node 的 `--jitless --v8-pool-size=1` 默认设置。
- 移植只读共享 mmap 兼容修复，同时保留禁止后续写升级的权限上限。
- 工作区映射为 `/workspace`，临时目录为 `/tmp`；并非宿主整个文件系统的任意访问。
- **没有新增本机 PTY、桌面环境或任意 iOS 原生扩展兼容层**；混合 Node Worker/Linux 脚本仍遵守原有路由边界。

### 插件保护

- 插件管理器、原生插件协议、SDK、共享桥、运行时补丁锁与原有 SIWC 实现保持基线字节不变。
- 保留 1.7.0 的后台语音 `voiceCall` 保活实现；没有移入文件二删除该实现的改动。
- 不移入文件二无关的速度模式、Codex 新模型目录、秘密变量以及其他 UI/平台变更。
- 新增打包门禁，拒绝缺少 OAuth 资源、Linux framework、错误基线版本或未特化运行时的产物。
- 不保证所有第三方插件在 iOS 上都可运行：依赖桌面浏览器、PTY、原生 Node addon 或特定 Linux 内核能力的插件，仍需逐个实测。

## 验证结果

| 检查 | 结果 | 证明范围 |
|---|---|---|
| OAuth Node 回归 | 166 通过，0 失败，0 跳过 | 使用从原 IPA 提取的真实引擎依赖；测试副本加入 Google 特化；网络授权/模型响应使用测试夹具 |
| Linux 分流与系统盘授权 | 62 通过 | 使用原 IPA 已打包的 shell 解析器；覆盖普通脚本、Worker 分流及授权边界，不运行 iSH 内核 |
| 插件 SDK | 114 通过，1 跳过 | 原版 SDK 代码不变；临时测试宿主保活后通过，TypeScript 类型编译检查未运行 |
| OAuth 特化 Python 测试 | 4 通过 | 目录注入、打包白名单、漂移拒绝、独立宿主注册 |
| 内嵌资源 Python 测试 | 7 通过 | 使用夹具编译器验证 iOS/模拟器资源复制、失败传播与陈旧资源清理；不是 Apple 编译 |
| 新增打包门禁自测 | 5 通过 | 完整夹具及缺资源、错误版本、缺特化的拒绝行为 |
| 原生通道源码契约 | 5 通过 | 工程成员与原生通道覆盖检查 |
| Linux 工具链契约 | 2 组通过 | 说明、授权、退出码、测试入口；没有实际安装包 |
| iSH 补丁应用 | 通过 | 对固定 SHA256 的上游源码实际应用两份补丁；未编译内核 |
| 本地化合并、Python/Shell/YAML 语法、git diff 空白检查 | 通过 | 不等同于 Flutter 或 Xcode 编译 |

SDK 默认测试宿主曾因原版 `unref()` 定时器导致待完成 Promise 被取消；未改生产定时器，使用临时测试保活宿主复验后为上述结果。

尚未完成：Flutter analyze/widget 测试、Apple Swift/Xcode 编译、新 IPA 真机启动、Safari 实际 OAuth 授权、Linux 实际包安装及第三方插件真机回归。当前设备没有可用 Flutter/macOS Foundation 工具链；需要构建和真机验证才能确认最终可安装性。生成型 guest runtime 测试另需隔离的 OHOS-patched 前缀，不能拿缺少前置环境的失败冒充产品故障或通过。

## 构建入口（本次未执行）

新增工作流：`.github/workflows/ios-170-oauth-linux.yml`。

- 仅 `workflow_dispatch`，不会因为该工作流的 push 事件自动执行。
- macOS 26、Xcode 26.6、Flutter 3.47.7、Node 24.22.1，沿用官方固定版本与校验值。
- 构建顺序：依赖与文案 → 源码/资源回归 → Flutter 检查 → 引擎准备 → 基于组合后引擎的 OAuth/路由测试 → iSH 设备 framework → 未签名 App → 防漏包门禁 → IPA。
- 输出：`dsh-go-1.7.0-oauth-linux-unsigned.ipa` 和 `SHA256SUMS`，版本 `1.7.0`、构建号 `2`。
- 只上传 Actions artifact，不创建 Release、不发布商店、不写仓库内容。
- 原仓库其他已有工作流可能有 push 触发条件；本次没有推送，也没有运行任何工作流。
- 签名与安装另行处理。覆盖安装前备份现有 App 数据，不要先删除旧 App；保持 Bundle ID 不等于能保证所有签名工具保留数据。

## English notes

This source integrates only the requested OAuth and Linux enhancements onto the exact upstream v1.7.0 commit. It preserves the original plugin SDK, bridge, runtime locks, SIWC platform restrictions, and background voice-call lifecycle. Linux scope is the supplied donor's iSH/Alpine execution environment, not a new PTY or arbitrary desktop compatibility layer. No new IPA was compiled, no GitHub push or release was performed, and real-device OAuth/Linux/plugin acceptance remains outstanding. The added workflow is manual-only and publishes unsigned build artifacts, not a Release.
