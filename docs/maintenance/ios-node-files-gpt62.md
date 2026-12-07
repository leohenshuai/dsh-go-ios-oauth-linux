# iOS Node 文件策略与 GPT-6.2 定向适配

[English](ios-node-files-gpt62.en.md)

## 基线与范围

正确基线仓库 `leohenshuai/dsh-go-ios-oauth-linux`，分支 `feature/ios-170-speed-stream-20261207`，提交 `ee347e73fc6573d42e9dc42a1fe7f7f7edbee963`。此前基于默认分支 `02c19cb6` 的交付已被本次结果替代，不应继续用作构建基线。本次从功能分支重新移植并验证，保留其流式附件与速度档位改动。当前仍是源码修改，未改写正在运行的 App 或引擎。

## 文件访问

原 iOS Node Worker 把工作区/临时目录同时当作读写允许列表，导致用户上传到工作区外的附件即使可由原生文件工具读取，也无法由 Node 读取或复制。

通过 iOS 专用特化将一次性执行票据的 DSH 文件策略传给直接 Node 与 shell 内 Node 两条路径：

- `read-only`：允许原生系统已允许的读取，禁止文件修改。
- `workspace-write`：允许原生读取；写入只限工作区、私有临时目录和策略明确配置的额外可写目录。
- `danger-full-access`：允许原生宿主可访问的文件效果，不扩大 iOS 容器或系统授权。
- 未携带可信策略的 raw/plugin 调用：维持原工作区限制，不从路径、环境变量推断授权。

复制操作分开检查来源读取与目的地写入。可写权限跟随 Worker 自己打开的 FD 和 FileHandle；读取外部文件不会取得修改它的权限。覆盖普通方法及 FileHandle 原型方法，并将 `readFile({flag:'w+'})` 等具写入效果的选项计入写入检查。

默认 HarmonyOS 源码未修改；iOS 构建时生成覆盖文件。此机制仍是部分执行的兼容边界，不是可抵抗任意恶意 JavaScript 或路径竞态的 OS 沙箱。Linux 客体挂载范围和系统盘单次审批没有改变。工作目录/chdir 仍限制在会话工作区。

## GPT-6.2

从经 SHA-512 完整性校验的 `@earendil-works/pi-ai@1.8.0` 定向移植模型目录，依赖继续锁定 `1.5.0`，未整体升级 SDK：

- OpenAI API：`gpt-6.2-astra`、`gpt-6.2-sol`、`gpt-6.2-astra-healthcare`、`gpt-6.2-sol-healthcare`。
- Codex OAuth：`gpt-6.2-astra`、`gpt-6.2-sol`。

上下文、价格、图像限制、能力与推理等级映射保留上游数据，不在不同提供商之间套用同一上下文值。新增条目不代表账号拥有使用权限。Sign in with ChatGPT 的独立动态目录保持原机制。

Codex 的两个 GPT-6.2 模型构造请求时忽略显式 temperature（包括审核器默认值），避免服务拒绝该参数；既有模型请求行为保留。OpenAI API 路线的采样行为未做未经验证的修改。此补丁使用锁定引擎支持的推理等级（至 `max`）；官方 Codex 目录另有 `ultra` 自动委派档位，本次不冒充支持该新执行能力。

来源、完整性与 MIT 许可见 `runtime/provider-discovery/gpt62-provenance.json` 和 `GPT62-LICENSE.txt`。可用 `tooling/generate-gpt62-backport.py` 从两份经校验的上游 tarball 复现补丁。

功能分支已有的速度档位补丁先应用，GPT-6.2 补丁紧随其后；Codex 文件的哈希链从速度补丁输出开始重新计算，原速度补丁及其 pins 不变。保留基于最终请求体计算的 SSE/WebSocket 路由提示。按原策略，6.2 模型未显式声明 Ultrafast 时仍回落为 priority；不会仅凭 Astra 名称推断加速权限。

## 验证

当前环境实际运行：

- Node 文件权限回归：13 通过、1 跳过。覆盖三种模式、sync/callback/promise/stream/blob/FD/FileHandle、复制、路径回退、只读、防截断 flags、原型方法和无票据调用。
- 符号链接写入测试未运行：当前 Linux 文件映射拒绝创建符号链接；未将跳过算作通过。
- Python 补丁/哈希/目标登记/旧模型不变/上游元数据校验：3 通过。
- Node GPT-6.2 请求构造与速度集成单元测试：10 通过。执行实际补丁中的构造函数、速度 onPayload 与 SSE/WebSocket 路由提示代码；转录转换依赖使用桩，不是完整 SDK/服务验证。
- 功能分支原速度策略测试：6 通过；OAuth 源码/打包契约：4 通过。
- 原严格补丁工具测试：33 项中 31 通过、1 因缺少可选源包跳过、1 因 Linux 文件映射不支持 os.link 而报错。未将该环境错误写成通过，也未修改原测试来掩盖它。
- 核心新增/速度回归合计 32 通过、1 跳过；计入上述原测试合计 67 通过、2 跳过、1 环境错误。
- 完整 Flutter/Xcode/IPA 构建、完整 SDK 速度测试、真实付费模型调用、已安装 App 的附件复制验证：未运行。需要对应构建工具、签名环境与账号。

复现（Node 24.22.1、Python 3；输出目录必须尚不存在）：

```sh
python3 tooling/ios/tests/node-file-policy-generate.py "$PWD/.node-file-fixture"
DSH_IOS_NODE_TEST_ROOT="$PWD/.node-file-fixture" node --test tooling/ios/tests/node-file-policy.test.mjs
DSH_PI_AI_BASELINE_TAR=/path/pi-ai-1.5.0.tgz DSH_PI_AI_LATEST_TAR=/path/pi-ai-1.8.0.tgz DSH_GPT62_TEST_ROOT="$PWD/.gpt62-fixture" python3 runtime/tests/piai-gpt62-models.test.py
DSH_GPT62_TEST_ROOT="$PWD/.gpt62-fixture" node --test runtime/tests/piai-gpt62-request.test.mjs
```

## 应用

按仓库现有 iOS 构建入口重新生成运行时并编译/安装 App；运行时特化与模型补丁需进入同一构建。新增回归已接入现有 iOS Actions 工作流。该工作流不会因功能分支的普通 push 自动启动，需 workflow_dispatch 并将 ref 指定为 `feature/ios-170-speed-stream-20261207`，diagnostic=false。必须核实运行的 headSha 等于实际推送提交，不能把旧构建或单独的 ipa-candidate 当成最终成功。

当前执行环境没有 git、gh、GitHub Token 环境变量或 gh 登录配置；因此尚未提交、推送或触发远程构建。后续需要安全的 GitHub 写入/工作流授权，不应在聊天或源码中放入 Token。

仅刷新 Harness 网页或把源码放进工作区不会更新手机已安装引擎。安装后应验证：附件复制、三种文件策略、模型目录、两个 Codex GPT-6.2 模型的文本与工具调用，以及审核器在启用状态下的请求。
