# Codex Handoff

最后更新于 2026-12-23

本文件是每轮 Codex 任务结束时需要维护的项目交接记忆。如果项目方向、架构、API 契约、风险或下一步发生变化，必须同步更新。

## 接手前必读

每次开始任务前，先读：

1. `../AGENTS.md`
2. `DOCS_INDEX.md`
3. `PROJECT_CONTEXT.md`
4. `ARCHITECTURE.md`
5. `API_CONTRACT.md`
6. `CODEX_HANDOFF.md`

不要因为当前 prompt 没提到，就推翻已有路线。若用户明确要求与文档冲突，先说明冲突，再按用户最新明确指令执行，并更新对应文档。

## 当前真实状态

- AliceMobile-iOS 是 SwiftUI 原生数字伙伴 Demo。
- 首页是语音优先 Avatar 舞台，不是传统聊天 App。
- 当前主线是 Rive / SwiftUI fallback，不切 VRM。
- RiveRuntime 已接入，正式 `alice_avatar.riv` 缺失时必须继续走 SwiftUI fallback。
- Mock / Localhost / LAN IP、Health Check、Settings、Design Tokens、AvatarRendering 抽象已完成。
- Remote 接 `/api/health`、`/api/dialogue` 与 `/api/memory` 共享记忆管理（分页及单条版本化更正/忘记）。
- 本地 Voice Output 使用 `AVSpeechSynthesizer`，不接后端 `/api/tts`。
- iOS 不接 RAG、n8n、Qdrant、VRM、SceneKit、RealityKit、WebView。
- Web 项目 `myproject-Alice` 是只读参考，不允许修改。

## 最近完成内容

- 对齐 `/api/dialogue` contract：`reply/reply_text`、`companion_state`、`avatar_directive`、`memory_status`、`tts_status`。
- Mock responder 改为固定 mock contract，不再做本地人格、记忆、情绪推断。
- Settings 显示 connection、backend URL、renderer、Rive asset、memory、Voice Output 状态。
- `VoiceOutputService` 使用 iOS 本地 `AVSpeechSynthesizer` 做语音播放 fallback。
- 新增长期记忆文档结构：`AGENTS.md`、`DOCS_INDEX.md`、`PROJECT_CONTEXT.md`、`ARCHITECTURE.md`、`API_CONTRACT.md`、ADR。

## AL13 恢复与本轮验证

- 已从 `0b0b1b8` 恢复工程 `project.pbxproj`、workspace 内容、`Package.resolved`、`ContentView.swift`、单元测试和两份 UI 测试模板，共 7 个文件；恢复时逐字节核对一致。后续 AL14/15 已修改入口和业务测试，不能再将当前文件称为逐字节历史副本；尚未提交。
- 保留 `RiveRuntime` 6.20.5、iOS deployment target 26.5、Swift 5；AL13 恢复阶段未修改业务源码。用户已有的 `AGENTS.md`、`docs/DOCS_INDEX.md` 改动未覆盖。
- 静态检查通过：工程 plist、workspace XML、依赖锁定版本与 revision、14 项测试计数和已跟踪 diff 的空白检查。
- 14 项原单测在无外部依赖的临时 macOS Swift Testing 包中全部通过。该包使用原模型、API client、settings、ViewModel、语音服务和 Rive 状态映射源码，仅原样提取 Avatar 的两个值类型，保留 Swift 5、默认 MainActor 与 approachable concurrency 设置。测试使用隔离 defaults 和 Mock/fixture，不启动 iOS App。
- 上述结果只覆盖业务逻辑，不能作为完整 iOS/Rive 构建或模拟器目标验收。当前 Xcode 为 26.6，本机已有 iOS 26.5 模拟器；标准 SwiftPM 缓存路径缺失且 Xcode DerivedData 为空，无法满足 Rive 离线构建前提，因此本轮未执行原 Xcode build/test。
- 未运行 UI 模板、真实 App、真实语音播放、backend 网络联调或 Rive runtime/正式素材验收。原 Xcode 单测为 App-hosted target，后续执行会启动宿主，需隔离既有 App 数据。
- 环境核查仅调用 `simctl list`，但 Xcode 自动输出了 `Install Started … Install Succeeded`，随后修复 CoreSimulator 服务版本差异；未主动调用安装或下载命令，不能据此声称环境完全未变。

## AL14–AL16 范围

- AL14：iOS 优先消费 canonical `dialogue.v1`，主请求使用 `/api/dialogue` 的非 stub provider，接通会话内 API token 与 memory 鉴权；保留旧 envelope 兼容，让远程失败和后端降级可见。
- AL15：请求、AVSpeech 与 idle 生命周期。
- AL16：共享记忆入口。
- Rive 缓存缺失仅阻塞原 iOS 构建/模拟器验收，不改变上述实现范围；正式 Rive 素材验收仍为独立待办。

## AL14/15 实施与验证（2026-12-08；12-09 收集完成结果）

- AL14 已接通 canonical `dialogue.v1` 优先解码及旧 envelope 兼容；损坏成功响应不能变成空回复/空 ready。Remote 请求默认非 stub provider，访问 token 仅存在 ViewModel 内存中，切模式/URL 清空；dialogue/memory 使用 Authorization，health 不带 token。含凭据组件的 URL 不持久化或展示，默认 URLSession 拒绝重定向。实际回环验证见下方 12 月 19 日记录。
- Remote 失败保持可见，禁止客户端额外生成 Mock 成功；后端明确 Stub/fallback 会单独标注。Mock 模式仍可主动选择。
- AL15 持有 send/health/idle 任务并使用 revision 保护：新消息、切角色、清本地记录、连接/模型/记忆配置变化、退后台或页面消失取消旧任务和播音。迟到的成功/错误/idle 不改当前状态。发送状态同步建立；有新草稿时 UI 允许显式替换当前请求。回前台只恢复交互，不自动重发。
- AVSpeech 每次播放按 utterance 身份及 UUID 处理完成/取消；停止先使 continuation 失效，迟到旧 Task 的取消不会停止新播放。关闭语音独立失效该次播放，重新开启不会让旧完成回调恢复 completed 状态，也不因此取消仍在获取的文本回复。
- 可复现命令 `python3 scripts/check-swift-logic.py`：只用现有 Swift 工具，把实际业务源码/测试复制到自有临时 macOS SwiftPM 包，结束清理。最后一次 build 16.98s，**44 项测试/3 套全部通过，退出码 0**（28 项模型/契约/设置，9 项对话生命周期，7 项语音 driver）。含实际 URLSession + 本地 URLProtocol 的 Task.cancel/stopLoading 检查，不开 socket、不访问后端。首次 43 项执行中新增语音开关回归确实失败，修复独立 playback revision 后才通过最终 44 项。
- `ContentView`、`CompanionHomeView`、`SettingsSheet` 的 Swift 语法 parse 与相关 diff 检查通过。macOS harness 不编译 SwiftUI/Rive 视图，不是完整 iOS 类型检查或 App-hosted test；缓存前提仍不满足，未安装依赖、未运行原 Xcode build/test、模拟器/真机、真实 AVSpeech、麦克风、live backend 或 provider 调用。
- 上述44项为AL14/15当时结果；AL16实现及新增验证见下节，不由旧fetchMemory解码推定完成。

## AL16 实施与验证（2026-12-09）

- Settings导航增加当前角色长期记忆管理页；独立管理模型严格解码分页、ownership和版本，支持GET游标列表、PATCH更正、DELETE单条忘记。管理列表与对话召回独立；旧session/global归属兼容且显示迁移限制，Mock不伪造共享列表。关闭Memory仍可管理已有条目，开关本身不删除。
- 管理协调器统一分页/编辑草稿/写锁，拒绝重复写和游标不前进；409保留草稿、刷新后再编辑，其他未知写结果明确“可能已提交”，不自动重试。更正或忘记成功按响应第一页刷新，historyReset才取消当前旧对话并重置上下文计数，原聊天显示保留；幂等删除不取消新轮。
- Chat发送及重生成绑定管理写锁，嵌套状态变化会更新按钮。角色、会话、连接、Memory开关、后台及关闭管理页使旧请求失效，迟到读写响应不能覆盖新上下文。会话改变同时重绑定摘要，重新进入管理页先读取后端。
- `python3 scripts/check-swift-logic.py` 最终 **56项/4套全部通过，exit0**，编译20.25s、测试0.310s；原44项加12项AL16管理API/分页/版本/HTTP错误、legacy/空末页/目标不在第一页、409与未知结果、锁、关闭/换上下文及Chat联验。初次新增fixture编译因误写构造参数userDefaults失败，修为实际defaults后54项通过；新增会话/兼容边界后最终56项通过。仅临时macOS真实业务源码＋传输/driver替身，无真实库/模型/后端调用。
- 管理页、Settings、首页SwiftUI语法parse及相关diff检查通过；项目同步文件组会纳入新增Swift文件。完整iOS/Rive类型检查、模拟器/真机交互仍待验，未安装依赖/执行真实迁移。独立源码契约审查未发现后端字段不一致；该审查不替代上述待验项。实际HTTP互操作见下节。

## AL16 双端 HTTP 互操作（2026-12-10）

- 新增独立显式入口 `scripts/check-backend-integration.py` 与 `scripts/integration/MemoryInterop.swift`。编译真实业务源码，以实际URLSession访问有期限的自有loopback隔离后端；默认不属于逻辑测试，不读取 `.env`，无安装/真实库/模型调用。编译限180秒、运行限480秒；写失败不自动重试，输出仅阶段码和安全状态。
- `--compile-only` 实际通过，11.14s、exit0；4种缺参数/未确认/非法URL入口在编译与网络前拒绝。首次普通沙盒HTTP运行在请求/解码阶段失败，服务侧核对未提交iOS消息；增加安全阶段诊断并获准访问该自有loopback端口后，实际运行编译10.11s、最终 **exit0**。
- Web真实 `ApiClient`＋`ApiAccessSession` 在 `web-fixture` 写入目标；Swift真实 `AliceAPIClient` 在 `ios-fixture` 获取 canonical `dialogue.v1` Stub响应、读取同角色共享条目、验证另一角色隔离，再更正；Web读取该更正并更新新版本；Swift旧版本写取得409，刷新后单条忘记，重复DELETE得 `unchanged=true/historyReset=false`。
- Swift再写22条合成Stub记忆，真实客户端默认20条跨页读取成功，缺/错访问字符串均401，禁止Origin为403。Web最终读取确认目标消失、22条其他记忆仍分两页可见；后端只读snapshot确认原Web两条聊天保留、iOS正常裁剪为12条、active/pending=0。隔离服务所有者确认退出0及自有进程/临时数据清理，external/model calls=0。
- 复现与两端阶段顺序见 `DEMO_ACCEPTANCE.md`。本轮只增加验收工具及文档，生产Swift源码未再修改，复用前节56项逻辑测试证据。**这是实际socket/HTTP互操作、合成Stub数据验证，不是原生iOS构建/UI、真实AVSpeech或live模型验收。**

## AL16 互操作防误连（2026-12-18）

- 收紧验收脚本的回环地址与端口校验。Swift 在第一轮和交互等待后以无鉴权健康请求核对夹具标记，探测和自定义 CORS 会话都禁止重定向。标记仅防止误填普通后端端口，不替代访问控制。生产 Swift 文件没有改动。
- 22 种非法参数组合在编译和网络请求前均被拒绝。`python3 scripts/check-backend-integration.py --check-guards` 首次在旧 Swift 程序中检测出普通 200 服务未被拒绝。修复后编译耗时 9.02 秒，整体退出码 0。普通 200、错误版本 200、带正确标记的 503 和 307 四种临时服务分别只收到一次无鉴权的 `GET /api/health`，未收到写请求或重定向后的请求。
- 加固后重新执行完整正向联调，真实 URLSession 与 Web ApiClient 交替读写全部通过，退出码 0。忘记目标后仍有 22 条合成记忆分两页可见，Web 原聊天保留。夹具结束前 active 和 pending 均为 0，临时进程和数据已清理，外部及模型调用为 0。

## AL13–16 离线 iOS SDK 编译（2026-12-18）

- 在仓库根运行 `python3 scripts/check-ios-offline.py`。脚本通过 `xcrun` 定位本机编译器与 iOS Simulator SDK，读取工程的部署目标和 Swift 版本，使用独立临时目录编译原始源文件。它先检查当前编译器能否导入 RiveRuntime，若可导入则停止，以免误报回退分支覆盖。
- 本机 Swift 5 模式、arm64 iOS Simulator 26.5 下退出码 0。18 个应用源文件编译并链接耗时 8.72 秒，`vtool` 确认产物平台为 IOSSIMULATOR。4 个单测和 2 个 UI 测试源文件分别编译为目标文件，耗时 6.17 秒和 3.93 秒。编译包括 SwiftUI 预览宏、首页、设置、记忆管理和现有 SwiftUI 角色回退分支。测试未执行。
- 标准缓存仅发现 Rive 的校验记录，未找到锁定的 6.20.5 依赖包。本次未下载依赖、启动模拟器或运行应用。RiveRuntime 可用分支、完整 Xcode 工程构建、资源打包与原生交互仍需另验。

## AL14–16 取消、重发与记忆隔离（2026-12-19）

- 修复重新生成跨轮次和跨上下文重发的问题。新输入开始时清除旧的重发对象，只有当前轮成功才重新允许。切换会话、角色、连接、模型、凭据或记忆开关，以及服务端确认重置上下文时，保留聊天并禁用两个重发入口。连接和记忆开关变化同时重置两个记忆摘要。
- 发送与健康检查在进入客户端前检查轮次。所有远程接口在传输前后检查取消。默认远程客户端释放时显式关闭自建会话，保留调用方注入的会话。Mock 不创建默认会话。
- `python3 scripts/check-swift-logic.py` 新增 6 项修复前均失败。修复后 **62 项、4 套通过**。同一版 `python3 scripts/check-ios-offline.py` 通过，18 个应用源文件使用 iOS Simulator 26.5 SDK 编译链接 SwiftUI 回退分支，4 个单测和 2 个 UI 测试文件仅编译。未运行原生应用、Rive、真实播音或模型。
- `python3 scripts/check-backend-integration.py --check-transport` 使用默认客户端在 macOS 上实测 60 个重定向组合，无后续转发。认证范围、正文中途取消后服务端观察到断开、同一客户端取得下一条合成回复均通过。`--check-guards` 四项通过。重跑两端回环联调通过，含 409、幂等忘记、22 条两页、401 和 403。原 Web 两条聊天仍在，结束时无活动或等待请求，临时进程与数据已清理，外部及模型调用为 0。

## AL15 静音与丢失播音回调（2026-12-22）

- 修复前，内置 Mock 在关闭语音时仍触发了 `AvatarRenderContext.isSpeaking`。合成语音驱动停止且缺少完成回调时，等待也未能结束。两个回归用例均先失败。
- 修复后静音回复保留情绪并映射到文字动作。缺少匹配的完成回调时，启动宽限期 5 秒后每秒检查，连续两次空闲才标为播音未确认。回调重复或迟到不影响新轮，播放或暂停不中断。此时间设置尚未经过真机调校，驱动若始终报告播放或暂停，仍需显式取消。
- `python3 scripts/check-swift-logic.py` 编译 16.14 秒，**66 项、4 套全部通过**。新增覆盖静音下的说话指令、丢回调后恢复与再发、长句或暂停不误停、播音结束不返回 speaking。`python3 scripts/check-ios-offline.py` 通过，18 个 SwiftUI 回退分支应用源文件编译链接，4 个单测和 2 个 UI 测试源文件仅编译。使用替身驱动，未执行原生 App、Rive 或真实播音，未证实原生系统会丢失回调。

## TK-06 源码修复与验证（2026-12-23）

- 修复 409/未知写入失败后点击刷新会静默清空草稿的问题：同页条目保留 `editingID` 与草稿，离页条目转入 `draftWarning` 可见暂存并支持手动清除；`MemoryManagementView` 在 `requiresRefresh` 期间禁用输入框。
- 退后台后回前台且管理页仍打开时，仅调用 `restoreClient` 恢复刷新按钮可用性（不自动发读请求）；`openMemoryManagement` 显式捕获 LAN URL 校验错误，不再误报 Mock 模式；`triggerBodyPart` 及切 provider/model 不再误失效打开中的记忆管理页。
- 修正 `contractStateLabel` 对 `llm_only + fallback.applied` 误显 `"mock contract"` 的问题；`DialogueRequest` 新增并发送可选 `turnId`；`VoiceOutputService` 在 `#if os(iOS)` 下监听 `AVAudioSession.interruptionNotification` 及时止播复位。
- `python3 scripts/check-swift-logic.py` **67 项/4 套全部通过**（0.774s）；沙箱外 `python3 scripts/check-ios-offline.py` 通过（18 App 源码 8.84s、4 单测 6.94s、2 UI 测试 3.74s，SwiftUI 回退分支）。同步清理 `AGENTS.md`/`README.md`/`PROJECT_CONTEXT.md`/`RIVE_INTEGRATION.md`/`ADR-0003` 中的过时“仅接 health/dialogue”“失败回退 Mock”描述。
- **未修改 `project.pbxproj` 加 `NSAllowsLocalNetworking`**：因 `~/Library/Caches/org.swift.swiftpm` 仍为空、`RiveRuntime 6.20.5` 无法离线 `xcodebuild` 验证，留待恢复缓存后接入并做原生 App 与 LAN 真机验收。

## RT-02 状态管理、异常与语音生命周期修复（2026-12-24）

- `MemoryManagementViewModel.swift`：修复 `refreshNote` 在更新 `items` 与 `applySummary` 之前读取旧条数的计数滞后；新增 `uncertainMutation` 标志，确保退后台若处于写入中，回前台 `restoreClient` 保留“上次写入结果尚未确认”提示而不被常规提示覆盖。
- `ChatViewModel.swift`：`resetConnection` 重置 `companionState.isMock`（切离 Mock 后未发后端请求前不再误显 `"backend fallback (stub)"`）；`openMemoryManagement` 增加 `AliceMemoryClienting` 转换失败守卫。
- `AliceAPIClient.swift`：`postDialogue` 替换 `.backend` 错误文案时经 `safeErrorCode` 过滤错误码。
- `VoiceOutputService.swift`：通过 `nonisolated(unsafe)` 镜像在 `deinit` 中取消活跃 `monitor` 并抛出 `CancellationError`（不触碰 `@MainActor` `synthesizer`）。
- `CompanionHomeView.swift`：`ChatInputBar.sendColor` 对齐 `viewModel.canSendDraft`。
- `scripts/check-swift-logic.py`：启用 `MemberImportVisibility` 以对齐 Xcode 工程设置。
- **验证**：`python3 scripts/check-swift-logic.py` **69/69 通过（4 套，0.704s，含 `MemberImportVisibility`）**；`python3 scripts/check-ios-offline.py` 通过（18 App + 4 单测 + 2 UI 测试，SwiftUI 回退分支；`VoiceOutputLifecycleTests.swift` 新增测试含 1 条 `#WeakMutability` 编译提示）。未运行 `xcodebuild`、Rive 分支、`#if os(iOS)` 打断实测或真机/LAN 联调。

## RT-03.1 独立复核收尾（2026-12-24）

- 移除 `VoiceOutputService.swift` 中多余的 `nonisolated(unsafe)`、`pendingMonitor`、`pendingContinuation` 与 `deinit` 续体清理（因 `speak()` 挂起期间协程帧强持有 `self`，`playback != nil` 时不可能触发 `deinit`）；保留 `#if os(iOS)` `interruptionObserver` 移除与 `@MainActor` 单一状态机。
- `VoiceOutputLifecycleTests.swift` 替换为 `activePlaybackStopsCleanlyOnBackgroundAndInvalidation`，直接覆盖**播放过程中**失活止播与迟到回调防复活，并消除 `#WeakMutability` 警告。
- `python3 scripts/check-swift-logic.py` **69/69 通过（4 套，0.730s，零 warning）**；`python3 scripts/check-ios-offline.py` **通过**（`iPhoneSimulator26.5.sdk`，18 App 9.27s + 4 单测 7.26s + 2 UI 测试 3.78s，SwiftUI 回退分支）。未运行 `xcodebuild`、Rive 分支或真机音频打断实测。

## 当前风险

- 旧 `mobile-handoff` 文档是历史迁移资料，部分内容会提到未来 `/api/tts`、RAG 或 3D 方向。当前主线以 `PROJECT_CONTEXT.md` 和 `API_CONTRACT.md` 为准。
- 正式 `alice_avatar.riv` 未作为仓库必备资产时，Rive renderer 会切 SwiftUI fallback。
- `AppAPIMode.remote` 仍作为历史兼容 case 存在，但 Settings 只展示 Mock / Localhost / LAN IP。
- 本地 Voice Output 音色只是 Demo fallback，不是最终产品级 TTS。
- Simulator test 在 Codex 沙盒内可能出现 CoreSimulator 权限、SwiftPM 网络或 test runner 超时。

## 当前缺失

- 正式 Rive 素材和状态机验收。
- 原生App与后端的 `/api/dialogue` 界面联调；实际业务客户端的隔离Stub HTTP链路已验证，live模型体验另验。
- Memory 管理 UI 已实现，已覆盖逻辑回归和两端实际 HTTP 共享与冲突，原生交互验收待补。
- 云端 TTS 未进入当前主线。
- VRM / 3D 技术验证未开始，且不应进入当前主线。

## 常用命令

检查状态：

```sh
git status --short
```

文档-only 修改：

```sh
git diff --check
```

源码修改后的 compile-only build：

```sh
xcodebuild -project AliceMobile/AliceMobile.xcodeproj -scheme AliceMobile -configuration Debug -destination 'platform=iOS Simulator,name=iPhone 17' build
```

无 Rive 缓存时可先执行逻辑回归（不替代上方 iOS 构建）：

```sh
python3 scripts/check-swift-logic.py
```

单元测试：

```sh
xcodebuild -project AliceMobile/AliceMobile.xcodeproj -scheme AliceMobile -configuration Debug -destination 'platform=iOS Simulator,name=iPhone 17' -only-testing:AliceMobileTests test
```

如果沙盒内失败，优先判断是否是权限、SwiftPM 网络或 CoreSimulator 问题，再请求 `xcodebuild` 沙盒外权限。

## 已知环境问题

- Codex MCP `test_sim` 可能在 `Writing result bundle` 后超时。
- 沙盒内直接 `xcodebuild test` 可能无法访问 CoreSimulator 日志，或因 SwiftPM 网络受限无法解析 GitHub。
- Simulator test 可能出现 Mach error -308、CoreSimulator service invalid 或 result bundle 为空。
- 之前沙盒外完整 `xcodebuild test -only-testing:AliceMobileTests` 可通过。
- 如果出现这类环境错误，先重试沙盒外完整 `xcodebuild test`，不要直接判定代码失败。

## 下一步建议

1. 已接入跨端共享契约夹具 `docs/contracts/fixtures/canonical-contracts.v1.json`（与 `myproject-Alice` 字节一致，由 `check-swift-logic.py` 自动注入 `ALICE_CONTRACT_FIXTURE_PATH` 完成 70/70 离线单测校验）。
2. 在恢复 `RiveRuntime 6.20.5` SwiftPM 缓存后，补入 `NSAllowsLocalNetworking` 并执行完整 `xcodebuild`，在原生 App 中补验 Localhost/LAN `/api/health`、`/api/dialogue`、`AVSpeech` 打断与共享记忆管理 UI。
3. 补入正式 `alice_avatar.riv` 后，按 `RIVE_INTEGRATION.md` 验证 state machine inputs。
4. 按 `DEMO_ACCEPTANCE.md` 补 AL-16 原生交互验收；跨端 HTTP 脚本保留回归入口，云端 TTS 或 VRM spike 不因此获得授权。

## 任务结束规则

- 不自动提交 Git。
- 不修改 Web 项目。
- 不新增 secret、证书、token、`.riv`、`.vrm`、DerivedData 或 build 产物。
- 如果文档-only 修改，说明未跑完整 xcodebuild。
- 如果改了 Swift 源码，必须跑 compile-only build，能跑测试则跑测试。
