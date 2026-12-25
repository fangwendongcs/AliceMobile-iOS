# Architecture

最后更新于 2026-12-22

## 总体结构

AliceMobile-iOS 是 SwiftUI 原生 App。当前架构重点是把 Alice Core contract 解码成本地展示状态，再驱动 Avatar renderer 和 Voice Output fallback。

```text
CompanionHomeView
-> ChatViewModel
-> AliceAPIClient
-> /api/health or /api/dialogue

ChatViewModel
-> AvatarRenderContext
-> AvatarStageView
-> RiveAvatarView or SwiftUIAvatarView

ChatViewModel
-> VoiceOutputService
-> AVSpeechSynthesizer
```

## ChatViewModel 职责

`ChatViewModel` 是当前主界面的状态协调层。

负责：

- 管理 selectedPersona、messages、draft、isSending。
- 管理 avatarState、currentAffect、companionState、avatarDirective、ttsStatus。
- 管理 memoryState、memoryEnabled。
- 持有共享记忆管理协调器，将其写锁映射到发送/重生成可用性；确认 historyReset 才取消旧对话并更新摘要，保留聊天显示。
- 管理 apiMode、backendBaseURL、healthStatus，以及仅驻留内存的访问 token、provider/model 选择。
- 发送 `DialogueRequest`。
- Remote 失败时显示可恢复错误，不生成本地 Mock 成功；后端 Stub/fallback 明确标注。
- 将 `DialogueResponse` 映射为 UI 状态和 `AvatarRenderContext`。
- 调用 `VoiceOutputing` 做本地语音播放。
- 持有 send/health/idle Task，用 revision 拒绝切上下文或取消后的迟到结果；ContentView 的 scenePhase/消失事件取消工作，回前台不自动重发。
- `isSending` 在创建 Task 前同步设置。有新草稿可替换旧请求；关闭语音使用独立 playback revision，使旧完成回调失效而不取消文本请求。

不负责：

- 不做长期记忆写入策略。
- 不做人格、情绪、tone 决策。
- 不直接绑定具体 Rive 文件、VRM 文件或渲染 runtime。
- 不保存 provider secret。

`VoiceOutputService` 通过 `SpeechSynthesizing` driver 使用 AVSpeech；每次播放保存独立 UUID、utterance 和 continuation。停止先清除当前播放，再停止 driver；完成回调只匹配当前 utterance，取消处理只匹配当前 UUID。这个边界允许用合成 driver 验证取消竞态，真实声音和系统音频行为仍需设备验收。

## AppSettingsStore 职责

`AppSettingsStore` 只保存本地非敏感设置：

- `sessionId`
- `selectedAvatarId`
- `memoryEnabled`
- `voiceOutputEnabled`
- `apiMode`
- `backendBaseURL`

`Localhost` 模式固定用于 Simulator 默认地址 `http://127.0.0.1:3000`。`LAN IP` 模式允许用户输入 Mac 局域网 URL，但不得把个人 IP 写死进核心代码或文档。

## AliceAPIClient 职责

`AliceAPIClient` 是后端契约访问层。

当前职责：

- `health()` 调用 `/api/health`。
- `sendDialogue(_:)` 调用 `/api/dialogue`。
- `fetchMemory(...)` 读取旧摘要；`AliceMemoryClienting` 的 `listMemories` / `mutateMemory` 支持管理用游标列表、版本化单条更正/忘记，独立于模型召回数据。
- 解码 `{ ok, data, error }` envelope。
- 在 mock 模式返回固定 mock contract。

`MemoryManagementViewModel` 负责单编辑草稿、分页、全局写锁、冲突/未知写入结果的刷新门禁。后端决定归属、敏感内容、召回和历史抑制，iOS不复制记忆业务规则。管理页位于 Settings 导航内；角色、会话、连接配置、后台/关闭使管理 revision 失效，忽略迟到读写结果；重新打开先刷新，不重放写入。记忆开关关闭不阻止管理旧条目。

边界：

- 不直接调用 OpenAI、MiniMax、Qwen、DeepSeek、n8n、Qdrant 或 TTS provider。
- token 只从 ViewModel 会话内传入 Authorization header，不持久化；默认 transport 拒绝重定向。
- 不把后端业务逻辑复制到 iOS。

## Models 职责

`DialogueModels.swift` 是 Swift 侧 contract 模型层。

当前优先字段：

- `reply_text` 优先，兼容旧 `reply`
- `companion_state`
- `emotion`
- `tone`
- `avatar_directive`
- `memory_event`、`tts`、`contract`（兼容旧 `memory_status` / `tts_status`）

旧 `affect` 仍兼容，但只作为 fallback，不是未来主契约方向。

## AvatarRendering 抽象

`AvatarRendering` 定义 renderer 边界。业务状态通过 `AvatarRenderContext` 传入。

当前实现：

- `RiveAvatarRenderer`
- `SwiftUIAvatarRenderer`

未来可选：

- `FutureVRMAvatarView` 只能作为 spike 或独立技术验证出现，不进入当前主线。

约束：

- 业务逻辑不能直接绑定 Rive、VRM 或具体资源文件。
- renderer 只表现 `avatarState`、`affect`、active body part。
- renderer 不决定人格、记忆、情绪或 tone。
- `.riv` 缺失时必须显示 SwiftUI fallback。

## SwiftUIAvatarView 职责

`SwiftUIAvatarView` 是无外部资产的 fallback renderer。

负责：

- 在 Rive asset 缺失时保持 Demo 可运行。
- 表现 speaking、listening、thinking、reacting、error 和 body-part tap 状态。

不负责：

- 不替代 Rive 正式素材。
- 不实现独立业务规则。

## RiveAvatarView 职责

`RiveAvatarView` 在 bundle 存在 `alice_avatar.riv` 且 `RiveRuntime` 可用时使用。

约定：

- 文件：`alice_avatar.riv`
- State machine：`AliceAvatar`
- Inputs：`avatar_state`、`emotion`、`tone`、`intensity`、`is_speaking`
- Triggers：`tap_head`、`tap_arm`、`tap_leg`、`tap_body`、`tap_chat`

`RiveAvatarStateMachineBridge` 负责稳定数字 code 映射。

## FutureVRMAvatarView 边界

当前没有 `FutureVRMAvatarView` 实现。后续如要做 VRM，只能先作为 Phase 5 spike：

- 不替换 Rive 主线。
- 不引入 SceneKit / RealityKit 主线改造。
- 不迁移 Web Three.js / FBX runtime。
- 不改动 Alice Core contract。

## VoiceOutputService 职责

`VoiceOutputService.swift` 当前提供 `VoiceOutputing` 和 `AVSpeechVoiceOutput`。

职责：

- 使用 iOS `AVSpeechSynthesizer` 做本地 Voice Output fallback。
- 播放期间通知 `ChatViewModel` 进入 speaking 状态。
- 正常结束或取消时，释放该轮的等待和状态检查任务。若完成回调一直缺失，从启动 5 秒后开始每秒检查一次，连续两次确认驱动既未播放也未暂停后，标为无法确认结束。保留文字，允许下一轮播音。驱动报告播放或暂停时不设固定的整句时限。
- 关闭语音时，`ChatViewModel` 把说话指令映射到文字回复动作，保留情绪，不激活波形或 Rive 说话输入。播音结束后，若返回目标仍为 speaking，按 idle 处理。

边界：

- 不调用 `/api/tts`。
- 不保存 TTS provider key。
- 不追求最终产品级音色。

## Mock / Remote 模式边界

Mock：

- 不访问后端。
- 返回固定 mock contract。
- 不根据用户文本做长期记忆、情绪、人格推断。

Localhost：

- 给 iOS Simulator 使用。
- 默认 `http://127.0.0.1:3000`。

LAN IP：

- 给真机调试使用。
- 用户手动填写 Mac 局域网 URL。

Remote 失败：

- health 或 dialogue 失败时显示 disconnected。
- 展示 system 错误，不自动转成 Mock。
- App 不崩溃。

## 安全边界

- iOS 不保存 provider secret。
- iOS 不保存 n8n key、Qdrant credentials、TTS secret、OpenAI key 或证书；后端访问 token 只驻留当前 ViewModel 内存，切换目标清除。
- iOS 不读取 `.env`。
- 非敏感调试 URL 可存本地 UserDefaults；拒绝并清除含 userinfo/query/fragment 的值，不进入代码库。
