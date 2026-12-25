# Demo Acceptance

本文用于 AliceMobile-iOS 的本地 Demo 录屏和手动验收。目标是验证原生 SwiftUI、Mock/Backend contract、Avatar state、Voice Output、Memory badge 和 Rive fallback 的完整路径。

## 推荐录屏路径

1. 打开 App，默认进入 `Mock` 模式。
2. 选择 Alice / Shiro / Wambo 中任意角色。
3. 打开 Settings，确认 Voice Output 为 On，并查看 Connection 的 Mock/Localhost/LAN 状态与 Avatar 的 Rive 状态。
4. 回到首页发送一条中文消息。
5. Avatar 应进入 `speaking`，同时播放 iOS 本地语音。
6. 语音结束后 Avatar 应回到 `idle`。
7. 再次打开 Settings，展示 Mock/Localhost/LAN、Voice Output、Rive asset ready / SwiftUI fallback 状态。

## 默认 Mock 路径

1. 打开 `AliceMobile/AliceMobile.xcodeproj`。
2. 选择 `AliceMobile` scheme 和 iPhone Simulator。
3. 启动 App 后保持 `Mock` 模式。
4. 发送一条中文消息。
5. 首页状态应显示：
   - `mode = Mock`
   - `contract = mock contract`
   - `avatar_state` 从 `thinking` 进入 `speaking`，本地语音结束后回到 `idle`
   - `directive` 来源为 mock contract
   - Voice Output 开启时，TTS 状态进入 `speaking` / `completed`
   - memory badge 显示当前长期记忆数量或 disabled

## Voice Output 路径

1. Settings > Voice 打开 `Voice Output`。
2. 回到首页发送消息。
3. 验收点：
   - 不需要输入 API Key。
   - 不调用 `/api/tts`。
   - 使用 iOS `AVSpeechSynthesizer` 本地 fallback 播放回复。
   - 播放期间 Avatar 状态为 `speaking`。
   - 关闭 Voice Output 后再次发送消息。即使后端指令为 speaking，仍应显示文字和情绪，波形和角色说话状态不应激活。内置 Mock 也覆盖该指令。

## 角色与 Avatar 路径

1. 切换 Alice / Shiro / Wambo。
2. 点击 Head / Arm / Leg / Body / Chat。
3. 验收点：
   - `avatar_state` 对应切到 head / arm / leg / reacting。
   - `emotion_tone` 与当前交互同步。
   - Rive 素材缺失时仍显示 SwiftUI fallback。
   - Settings > Avatar 显示 `Using SwiftUI fallback` 或 `Rive asset ready`。

## 取消与恢复路径

以下是 iOS App 手动验收项，macOS 逻辑回归通过不表示已完成本节：

1. 等待回复时输入并发送新消息，应立即替换旧请求；旧回复迟到不覆盖新轮，旧错误不弹回。
2. 请求或播音途中切角色、清本地聊天、修改连接/模型/记忆配置，旧结果不得回写当前界面。
3. 请求或播音途中退后台，再回前台，应保持可操作但不自动重发；新的发送正常工作。
4. 播放中关闭再开启 Voice Output，应保持停止，只有新回复才开始新播放；旧完成/取消回调不得将新播放提前结束。
5. 快速连续触发角色动作后发送消息，旧 idle 定时器不得打断 thinking/speaking。
6. A 回复成功后可以重新生成。发送 B 后，等待中或失败时，顶部菜单和聊天区均不可重新生成 A。切换会话、角色、后端、访问凭据或模型，以及更正或忘记后端返回 `historyReset=true` 时，两个入口都应失效。原聊天仍可见。
7. 换连接或访问凭据时旧记忆计数应消失，关闭再开启记忆也不应恢复旧计数。新回复或确认写入后再展示当前数据。
8. 播放较长回复，确保正在播音或系统暂停时不会被空闲检查提前切断。如果系统已停止却未确认完成，应显示语音失败提示、保留文字，下一轮仍可播音。检查系统打断和恢复时的行为，并记录设备及系统版本。

自动化入口 `python3 scripts/check-swift-logic.py` 使用实际业务源码、隔离 settings、合成 transport/voice driver；另含 URLSession 的本地 URLProtocol 取消检查。它不触发真实后端、AVSpeech 播音或 iOS App。

## Backend 试用路径

1. 启动 Web backend。
2. Settings > Connection 选择 `Localhost`，确认非 stub provider；需要鉴权时填写仅本会话使用的后端访问 token。
3. 点击 `Check`。
4. 发送消息。
5. 验收点：
   - `/api/health` 可用时 `connection = connected`。
   - `/api/dialogue` 返回 `avatar_directive` 时优先驱动 Avatar。
   - 401/403、网络或服务失败时 `connection = disconnected`，显示错误且不自动转 Mock。
   - 后端 `llm_fallback_stub` 回复须明确标注降级，不能作为真实模型验收。
   - 切模式/URL 后访问 token 清空，重启后不会恢复。
   - 真机调试时选择 `LAN IP` 并填写 `http://<mac-lan-ip>:3000`，不要把个人 IP 提交到 Git。

## 共享记忆管理验收

AL16 共享记忆管理的手动验收（尚不能由逻辑fixture替代）：

1. 连接同一隔离后端，在 Web 写入合成的显式记忆；iOS Settings > Memory > 管理当前角色的长期记忆读取同一条目。超过20条时验证加载更多，其他角色内容不可见。
2. Memory开关关闭后仍能管理旧条目；旧库显示会话归属及待迁移，不声称共享已启用。
3. 更正后 Web 刷新得到新内容；单条忘记后两端不再召回旧事实。聊天显示保留，临时上下文计数重置。写入期间发送/重生成不可用。
4. Web先并发更正，iOS旧版本保存须得到409并保留草稿；先刷新再编辑。模拟写响应丢失时提示“结果未确认”，不自动重发。
5. 挂起列表/写请求后切角色、会话、连接或退后台；旧响应不能改新页面或清除新角色的对话。返回后显式重新打开/刷新。
6. 401/403/503、损坏成功正文、unavailable 不显示成空 ready；Mock页明确不提供真实记忆管理。幂等DELETE不打断新轮。

### 显式启用的 HTTP 互操作检查

`scripts/check-backend-integration.py` 编译真实 `AliceAPIClient`/业务源码，通过 macOS URLSession 访问自有隔离后端。它不安装依赖，不读取 `.env`，不启动 Alice，也不属于默认 `check-swift-logic.py`。完整 iOS 构建与界面验收仍须单独执行。

互操作地址仅接受 `http://127.0.0.1:PORT`，允许一个结尾斜杠。端口为 1 至 65535 的十进制整数，不能含前导零、路径或参数。首次写入前及交互等待结束后，Swift 均先发送无鉴权的 `GET /api/health`，要求 2xx 且响应头 `X-Alice-Test-Fixture` 严格等于 `web-dialogue-v1`。此标记仅供 Web 测试夹具防误连使用，不能证明服务可信。仅使用本人启动的临时夹具和公开合成访问字符串，禁止连接日常服务或用户数据库。所有请求均禁止跟随重定向，包括检查 CORS 的独立会话。

```sh
# 仅编译，不请求后端。
python3 scripts/check-backend-integration.py --compile-only
# 仅在自有临时回环端口验证拒绝普通服务、错误标记、非 2xx 和重定向。
python3 scripts/check-backend-integration.py --check-guards
# 两个自有回环端口，检查应用默认 URLSession 的重定向、正文取消与后续请求。
python3 scripts/check-backend-integration.py --check-transport
# 由操作者先启动带独立合成数据且有期限的后端；PORT 替换为该服务实际端口。
python3 scripts/check-backend-integration.py --base-url http://127.0.0.1:PORT --ack-isolated-fixture
```

`--check-transport` 拒绝外部指定地址和夹具确认参数。脚本生成当次标记，先用无鉴权探测确认服务，再以合成数据请求。健康检查、对话、摘要、分页、更正、忘记分别覆盖 301、302、303、307、308 的同端口和跨端口目标。服务端检查请求次数、鉴权范围与 Cookie，并在正文中途停发，确认客户端取消后连接断开且能再次接收合成回复。该检查不启动 Alice。

带 `--base-url` 的互操作模式需交互终端，并由另一个实际 Web `ApiClient` 协作：

Web仓库保留 `scripts/testing/web-memory-interop.mjs`：在该仓库运行 `node scripts/testing/web-memory-interop.mjs --base-url http://127.0.0.1:PORT --phase PHASE --ack-isolated-fixture`，将 `PHASE` 按下列阶段替换为 `seed`、`update`、`verify-forgotten`；两端必须指向同一自有fresh夹具。

1. fresh 夹具中以 `web-fixture` 会话、`alice` 角色、`provider/model=stub`、`useMemory=true` 发送 `请记住：我的合成互操作旅行目标是苏州`。不得调用 LLM/TTS。
2. 启动 Swift 脚本。它以独立 `ios-fixture` 会话验证 canonical Stub 响应及角色隔离，读取 Web 记忆并更正为 `我的合成互操作旅行目标是杭州`。
3. 等待 `AL16_HTTP_AWAIT_WEB_UPDATE` 标记。Web 重新读取，核对内容与新版本后，带该版本更正为 `我的合成互操作旅行目标是南京`；确认提交后才在 Swift 终端输入 `continue`。
4. Swift 以保留的旧版本验证409、刷新并忘记目标、重复DELETE验证幂等；生成22条独立合成分页记忆，使用真实客户端默认20条分页读取，验证401及禁止Origin产生的403。最多23次Stub dialogue，不做模型调用；执行最长480秒，无自动写重试。
5. 必须再由 Web 读取确认目标已消失、分页项可见、原Web聊天记录保留。只有两端交替步骤都完成，才记录 HTTP 互操作通过。脚本输出仅阶段/断言码及安全错误状态，不打印内容或凭据。

任何写阶段失败先只读核对夹具状态，不直接重跑整套脚本。原生页面的写锁、后台切换、键盘/编辑与真实语音仍须按上方手动验收。

## 安全边界

- iOS 不保存 provider API key、n8n secret、Qdrant credentials 或 TTS secret。
- iOS 不接 `/api/tts`，本阶段只使用系统本地语音 fallback。
- 不提交真实 Bundle ID、证书、Provisioning Profile 或 Apple 账号信息。
- 不迁移 WebView、Three.js、FBX、DOM 或浏览器音频。
- 设计稿目录 `docs/design-references/` 保持 ignored。

## 当前已知限制

- 正式 `alice_avatar.riv` 尚未进入仓库时，Rive renderer 会显示 SwiftUI fallback。
- `RiveRuntime.xcframework` 首次构建需要 Xcode/SwiftPM 下载二进制包。
- Voice Output 使用系统本地语音，音色不是最终产品级云端 TTS。
