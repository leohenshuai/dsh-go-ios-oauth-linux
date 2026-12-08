# iOS 原生通道核对

Flutter 的 `MethodChannel` 能编译通过，即使 iOS 没有注册同名通道。2026-11-23 清点 `app/lib` 中直接声明的 51 条 `dsh/*` 通道：iOS 注册或显式提供空事件流的有 35 条。语音通话和普通消息朗读共用的 `dsh/speech` 已补齐；`test-channel-contract.py` 检查语音方法和 iOS 分发器一致，也要求新增的共享通道有 iOS 注册或在下表明确归类，避免再把缺少通道误报为麦克风故障。

下表按源码调用路径记录没有同名 iOS 通道的情况：

| 通道 | 当前 iOS 路径 | 后续工作 |
| --- | --- | --- |
| `dsh/companion_maps` | 本期地图交接只接了 Android；iOS 缺少通道时如实显示不可用，已有记录仍可查看和复制地址，不声称已经打开地图 | iOS 地图交接需单独实现 |
| `dsh/companion_reminders` | 伙伴小屋本机提醒只接了 Android 精确闹钟；iOS 上调用失败时提醒如实显示「还没设上」 | iOS 本机提醒需用 UNUserNotificationCenter 单独实现 |
| `dsh/companion_embeddings` | 伙伴小屋的本地语义检索只接了 Android（ONNX 小模型按需下载）；iOS 上调用失败时退回关键词检索 | iOS 本地向量需用 Core ML 单独实现 |
| `dsh/companion/always_on` | 伙伴常驻（前台服务保活）只接了 Android；iOS 上调用报缺少通道时按未开启处理 | iOS 没有对应的常驻机制，暂不移植 |
| `dsh/companion` | 伙伴「她会留意你的通知」只接了 Android（NotificationListenerService）；iOS 上入口不显示，调用缺少通道时按未开启处理 | iOS 不允许读取别的 App 的通知，不移植 |
| `dsh/companion_screen/state` | 伙伴看屏的屏幕状态事件只接了 Android（沿用手机操控）；iOS 上常驻不会开启，观察器从不订阅这条事件流 | iOS 不提供同类能力，暂不移植 |
| `dsh/attachment-files` | OHOS 专用附件接口 | 无需移植；iOS 走自己的文件入口 |
| `dsh/authorized-workspaces` | OHOS 手机文件夹授权（系统目录选择与持久授权）；Dart 侧尚未接入界面 | 无需移植；iOS 的工作目录授权走自己的路径 |
| `dsh/dynamic_color` | 缺失时退回预设配色 | 壁纸取色未实现 |
| `dsh/media_video` | 缺原生解码/纹理；页面明确说明不可在 App 内播放，并保留相册保存与外部打开 | **仍需实现 iOS 视频预览** |
| `dsh/paste` | 仅 OHOS（`PasteReader.ohos`）：系统粘贴按钮；其他平台用 Flutter 剪贴板 | 无需移植 |
| `dsh/phone/preview` | Android 后台预览流 | iOS 后台预览能力未对齐 |
| `dsh/phone/trace` | 手机操控按步计时的导出，只在 Android 开发者选项里 | iOS 没有同一套原生手机操控，暂不移植 |
| `dsh/phone/operator` | 手机快档仅接 Android；`app.dart` 只在 `Platform.isAndroid` 时挂载桥，iOS 目录不发布 `task` | 本轮不移植，无需注册占位通道 |
| `dsh/picture_shortcut` | 缺失时返回“不支持” | iOS 快捷方式用另一入口 |
| `dsh/secrets` | iOS 使用 Keychain 的 FlutterSecureStorage | 无需移植 OHOS 密钥接口 |
| `dsh/streaming_asr` | 仅 OHOS（`operatingSystemProvider == 'ohos'`）：系统流式识别做实时字幕；iOS 走 `dsh/voice` 与模型 | 无需移植 |
| `dsh/update` | Android 应用内安装器 | iOS 更新入口需单独设计，不能复用 APK 安装 |
| `dsh/web-files` | 仅 Android WebView 显式连接此选择器 | 核对 iOS WebKit 文件上传实际行为 |

同名通道的**方法**也需核对：`dsh/media` 的 `saveVideoFile` 已补成 iOS 相册写入（编译和静态契约已验证，实际相册写入尚未做）；`dsh/voice` 的 `streamingPcm` 仍缺少 iOS 原生实时 PCM 帧（调用方捕获失败后回退到原来的识别方式）；`dsh/pet_overlay` 的 `configureCompanion` 和 `reloadPack` 在 iOS 宠物画中画中尚无对应处理，因此 iOS 设置不再提供网页伙伴悬浮渲染选择，控制器也不会启动该路线。App 内伙伴页面不受此限制。`dsh/notify/actions` 在 iOS 注册为空事件流，不属于缺失通道。

## iOS 本机文件和命令设置

- `dsh/external-folders`：`pick` 通过 iOS「文件」选择目录；`list` 返回存储的 ID、显示名和可选挂载配置；`configureMount` 按 ID 设置或停用别名及读写权限。`browse` 仅列一级目录的文件元数据；`remove` 忘记书签，不删除源文件。`copyIntoWorkspace` 在界面确认后复制一个不超过 64 MiB 的普通文件，返回工作区下的相对路径；副本不随授权撤销而删除。此通道不接受宿主绝对路径或书签数据。
- iSH 命令按任务把已配置目录的原文件挂载到 `/mnt/external/<别名>`，任务结束后卸载。默认只读；写入同时要求挂载允许写回、命令策略允许写入，以及系统提供者实际授予写权限。配置路径不代表当前有挂载。iOS 授权对整个 App 进程生效，不是命令级系统隔离；工作区仍是命令的默认目录。
- `dsh/command-environment`：`list` 仅返回名称和启用状态；`reveal` 依界面操作返回单个值；`save` 和 `delete` 只改本机 Keychain。启用值在本机有策略票据的命令开始时注入，不用 `process.env` 作为存储，也不转发远程主机。获得变量的命令可以读取或输出它，不能把隐藏输入框当作命令输出脱敏。

真机验收用测试目录和假值，不用私人文件或真实密钥：

1. 分别从「我的 iPhone」和 iCloud Drive 选一个测试目录；挂载后从 Linux 读测试文件，再在「文件」里修改原文件，以新命令确认读取到变化。
2. 默认只读时写入应失败；显式开启写回后，用可写命令改测试文件、在「文件」里确认原文件改变。切回只读命令仍应拒绝写入。
3. 任务结束后停用挂载，再运行命令应不能访问原内容；重新启用后再撤销书签，确认重启 App 也不会恢复挂载。已存在的工作区副本应保留。
4. 检查未安装 Linux、提供者离线或文件未下载、授权失效和任务正运行时的提示，不能回退到其他目录或误报生效。用假环境变量检查启停后下一条本机命令的可见性。

这个清单只证明通道注册与静态调用关系，不证明真实设备上的麦克风、播放、后台、外部文件提供者或 WebKit 行为。新增共享 UI 功能若调用原生通道，应核对 iOS 注册、每个方法的返回类型和真机路径。
