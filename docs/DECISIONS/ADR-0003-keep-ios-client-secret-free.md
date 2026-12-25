# ADR-0003: Keep iOS Client Secret-Free

## 背景

Alice Core 可能使用 LLM provider、TTS provider、n8n、Qdrant 和其他后端服务。这些能力通常需要 secret。

## 决策

iOS 客户端不保存真实 provider key、TTS secret、n8n key、Qdrant credentials、证书或私钥。AL14 按用户授权允许显式输入后端 API 访问 token，仅保存在当前 ViewModel 内存；不写 UserDefaults、Keychain、日志或 URL，切换后端目标时清除。

## 原因

- 移动端包体可被反编译。
- 静态 token 容易泄露。
- Secret 应留在后端、凭证系统或用户登录后的短期 session 中。

## 后果

- App 不提供 provider key 输入框。
- 对话正文传 avatarId、sessionId、provider/model 名称、message；会话访问凭据只放 Authorization header。
- 当前 Remote 接 `/api/health`、`/api/dialogue` 及受鉴权的 `/api/memory` 共享记忆管理入口（AL-16 已实现源码，原生 UI 验收待补）。
- 云端 TTS、RAG、n8n、Qdrant 不进入当前 iOS 主线。

## 当前状态

Accepted。`.gitignore` 已覆盖常见 secret、证书、环境文件和构建产物。
