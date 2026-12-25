# API Contract

最后更新：2026-12-07

本文件记录 AliceMobile-iOS 当前实际消费的后端契约。更完整的历史交接见 `mobile-handoff/API_CONTRACT_FOR_IOS.md`，但当前实现以本文件为准。

## 总原则

- iOS 是 Alice Core 客户端。
- iOS 调后端、解码 response、展示状态、驱动本端 renderer。
- iOS 不复制 Web 后端 Persona / Memory / Emotion / Tone 业务逻辑。
- iOS 不接收或保存 provider key、TTS secret、n8n key、Qdrant credentials。后端访问 token 仅存在当前 ViewModel 内存中，不写 UserDefaults、Keychain、日志或 URL。
- Remote 失败必须显示可恢复错误，不自动转成本地 Mock 成功；显式 Mock 模式继续可用。

## Backend Base URL

Settings 中的连接模式：

- `Mock`：不调用后端。
- `Localhost`：Simulator 使用 `http://127.0.0.1:3000`。
- `LAN IP`：真机调试时用户填写 `http://<mac-lan-ip>:3000`。

不要把个人局域网 IP 写进核心代码或提交到 Git。Base URL 拒绝 userinfo、query、fragment；这些内容不会持久化或用于 Current URL 显示。

## GET /api/health

用途：后端可用性探测。

预期响应：

```json
{ "ok": true }
```

处理规则：

- 2xx 视为 connected。
- 非 2xx、网络失败或无效 URL 视为 disconnected。
- health 为公开可达性检查，不发送 token，也不证明 dialogue/memory 已获访问授权。

## POST /api/dialogue

用途：当前唯一 Remote 对话入口。

请求字段：

```json
{
  "message": "你好",
  "sessionId": "ios-session",
  "avatarId": "alice",
  "provider": "deepseek",
  "model": "",
  "systemPrompt": "",
  "options": {
    "useMemory": true,
    "useRag": false,
    "useWorkflow": false,
    "avatarId": "alice"
  }
}
```

Remote 默认明确选择 `deepseek`；Settings 可改为 `openai/qwen/custom`。空 model 由后端按 provider 解析，客户端不内置 provider key。Provider/model 选择当前仅随 ViewModel 会话保留。

当前优先响应字段（`dialogue.v1`）：

```json
{
  "ok": true,
  "data": {
    "reply_text": "...",
    "companion_state": "speaking",
    "emotion": { "name": "warm", "intensity": 0.48 },
    "tone": "gentle",
    "avatar_directive": {
      "state": "speaking",
      "emotion": "warm",
      "gesture": "soft_nod",
      "gaze": "user",
      "lip_sync": "auto",
      "intensity": 0.48
    },
    "memory_event": {
      "short_context_updated": true,
      "long_term_memory_changed": false,
      "badge": "context",
      "status": "ready",
      "session_id": "ios-session",
      "avatar_id": "alice"
    },
    "tts": { "status": "pending", "audio_url": null },
    "contract": {
      "version": "dialogue.v1",
      "renderer_agnostic": true,
      "consumer": "web_ios_shared_backend"
    }
  }
}
```

兼容字段：

- `reply_text` 优先，旧 `reply` 作为兼容字段；空回复、缺 data 和损坏 envelope 明确失败。
- `emotion` 支持 canonical 对象和旧字符串；`companion_state` 支持 canonical 字符串和旧对象。
- 旧 `affect` 仍可解码，但只作为 fallback。
- 旧 `affect.motion.slot` 只在 `avatar_directive` 缺失时用于派生 `AvatarState`。canonical directive 保留 gesture/gaze/lip_sync，并从 state 派生本地 motion slot。
- `memory_event`、`tts`、`contract` 保留在模型中；仅有 memory_event 时不声称已取得长期记忆列表。`tts.pending` 不代表播放成功，也不触发 `/api/tts`。
- `meta.mode=llm_fallback_stub` 或 `llm_stub` 明确显示后端降级/Stub；`model:null` 可解码，不能把请求的 provider 当作真实模型成功证明。

## GET /api/memory 与访问鉴权

- `POST /api/dialogue`、`GET /api/memory` 和单条记忆 PATCH/DELETE 通过 `Authorization: Bearer …` 使用当前会话访问 token；Settings 的 SecureField 只接受后端访问凭据，不能填写 provider key。切换模式或 Base URL 会清除 token。
- 默认 URLSession 为 ephemeral，禁用 cookie，并拒绝重定向；不把 token 放入 query/body。
- Memory 成功 envelope 必须有 `data.longTerm` 及其 `used/status/count/items`。缺失/损坏数据不能当成空 ready；unavailable 状态保留。Settings 的管理页使用独立管理模型，不能把对话的 memory badge 当成完整列表。
- HTTP 401/403 和服务失败保留状态及安全错误码；服务端原始错误正文不展示。

### 共享记忆管理

- GET `/api/memory?sessionId=…&avatarId=…&limit=20`；下一页显式传 `beforeId=longTerm.nextCursor`。ready 列表包含 `totalCount`、可空 `nextCursor`、`ownership`，条目按 ID 倒序且有不透明 `version`；不重排为对话召回顺序。客户端核对返回的 session/avatar，拒绝非法或不前进的游标。
- PATCH `/api/memory/:id` JSON：`{ sessionId, avatarId, expectedVersion, content }`，更正内容去首尾空白，1–240 UTF-16 位；敏感内容是否允许由后端判断。DELETE 同路径/JSON字段但不含 content；iOS不自行合成或增加version，不自动重试写请求。
- 成功返回 `longTerm` 刷新第一页；PATCH 另含 `item`，DELETE 含 `deleted`，幂等删除含 `unchanged:true`。只有 `historyReset:true` 才使当前角色客户端在途对话失效、重置上下文计数；原聊天显示保留。幂等 `unchanged:true/historyReset:false` 不打断当前对话。
- 409 保留编辑草稿并要求刷新；网络/取消/解码异常等无法确认写入结果时，同样要求刷新核对，不能把未知结果显示成“未保存”或自动重发。读取失败不清成空 ready。
- 单人同一后端按角色跨会话共享；旧库 `ownership.scope=session/migrationRequired=true` 显示尚未启用共享，不在iOS迁移。Memory 开关关闭仍允许管理已有条目，关闭本身不删除。Mock 模式不伪造共享列表。

## 当前不接的 API

- 不接 `/api/tts`。
- 不接 RAG API。
- 不接 n8n webhook。
- 不接 Qdrant 或 vector database。
- 不直接接第三方 provider API。

本地 Voice Output 由 `AVSpeechSynthesizer` 提供，和后端 TTS 无关。

## Fallback 规则

- Mock 模式返回固定 mock contract，`companion_state.is_mock = true`。
- Remote `/api/dialogue` 失败时，设置 connection 为 disconnected，显示 system 错误消息，不请求本地 Mock。
- Rive asset 缺失时，使用 SwiftUI fallback，不影响 dialogue。
- contract 缺少非关键字段时使用安全默认值。
- contract 解码失败时显示可恢复错误，不崩溃。

## 安全规则

- 不在 iOS 代码、plist、测试 fixture、README 或截图里出现真实 key。
- 不向用户提供 provider key 输入框。
- 后端访问 token 只允许用户显式输入并在本会话内使用，不内置、不持久化；当前后端的单 token 基线不等于完整登录系统。
