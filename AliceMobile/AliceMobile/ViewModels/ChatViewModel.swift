import Combine
import Foundation

typealias AliceAPIClientFactory = @MainActor (AppAPIMode, String, String?) throws -> AliceAPIClienting

enum BackendLLMProvider: String, CaseIterable, Identifiable {
    case deepseek, openai, qwen, custom
    var id: String { rawValue }
}

@MainActor
final class ChatViewModel: ObservableObject {
    let memoryManagement = MemoryManagementViewModel()
    @Published private(set) var personas: [CompanionPersona]
    @Published private(set) var selectedPersona: CompanionPersona
    @Published private(set) var messages: [ChatMessage]
    @Published var draft: String
    @Published private(set) var avatarState: AvatarState
    @Published private(set) var currentAffect: Affect
    @Published private(set) var memoryState: MemoryState
    @Published private(set) var companionState: CompanionState
    @Published private(set) var avatarDirective: AvatarDirective
    @Published private(set) var ttsStatus: TTSStatus
    @Published private(set) var isSending: Bool
    @Published private(set) var errorMessage: String?
    @Published private(set) var interactionNote: String
    @Published private(set) var healthStatus: BackendHealthStatus
    @Published private(set) var activeBodyPart: BodyPart?
    @Published var avatarRendererPreference: AvatarRendererPreference
    // Access credentials only live in this ViewModel, never in settings storage.
    @Published var backendAccessToken = "" { didSet { if oldValue != backendAccessToken { resetConnection() } } }
    @Published var backendProvider: BackendLLMProvider = .deepseek { didSet { if oldValue != backendProvider { invalidateContext(preserveMemoryManagement: true) } } }
    @Published var backendModel = "" { didSet { if oldValue != backendModel { invalidateContext(preserveMemoryManagement: true) } } }
    @Published private(set) var backendDialogueMode: String?
    @Published private(set) var backendMemoryEvent: DialogueMemoryEvent?
    @Published var voiceOutputEnabled: Bool {
        didSet {
            settingsStore.voiceOutputEnabled = voiceOutputEnabled
            if voiceOutputEnabled {
                if ttsStatus == .disabled {
                    ttsStatus = .notRequested
                }
            } else {
                voiceRevision = UUID()
                voiceOutput.stop()
                ttsStatus = .disabled
                if avatarState == .speaking {
                    setAvatarPlaybackState(.idle, source: "voice_disabled")
                }
            }
        }
    }

    @Published var memoryEnabled: Bool {
        didSet {
            guard oldValue != memoryEnabled else { return }
            invalidateContext()
            settingsStore.memoryEnabled = memoryEnabled
            resetMemorySummary(session: sessionId)
        }
    }

    @Published var apiMode: AppAPIMode {
        didSet {
            if oldValue != apiMode { clearConnectionAccess() }
            settingsStore.apiMode = apiMode
            healthStatus = apiMode == .mock ? .available : .unknown
        }
    }

    @Published var backendBaseURL: String {
        didSet {
            if oldValue != backendBaseURL { clearConnectionAccess() }
            settingsStore.backendBaseURL = backendBaseURL
            if AppSettingsStore.containsSensitiveURLComponents(backendBaseURL) { backendBaseURL = "" }
            if apiMode.usesBackend {
                healthStatus = .unknown
            }
        }
    }

    var apiModeLabel: String {
        apiMode.label
    }

    var sessionId: String {
        settingsStore.sessionId
    }

    var connectionStateLabel: String {
        if apiMode == .mock {
            return "mock"
        }

        switch healthStatus {
        case .available:
            return "connected"
        case .checking:
            return "checking"
        case .unavailable:
            return "disconnected"
        case .unknown:
            return "not checked"
        }
    }

    var currentBackendBaseURLDisplay: String {
        AppSettingsStore.effectiveBackendBaseURLString(mode: apiMode, lanBaseURL: backendBaseURL)
            ?? (apiMode.usesBackend ? "Backend URL required" : "Mock contract")
    }

    var contractStateLabel: String {
        if apiMode.usesBackend {
            if backendDialogueMode == "llm_fallback_stub" || (companionState.isMock == true && backendDialogueMode != "llm_stub") {
                return "backend fallback (stub)"
            }
            if backendDialogueMode == "llm_stub" {
                return "backend stub"
            }
        }
        if companionState.isMock == true {
            return "mock contract"
        }
        if !apiMode.usesBackend {
            return "local contract"
        }
        return companionState.status.isEmpty ? "remote contract" : companionState.status
    }

    var avatarDirectiveLabel: String {
        "\(avatarDirective.source) \(String(format: "%.2f", avatarDirective.intensity))"
    }

    var memoryBadgeLabel: String {
        let status = companionState.memoryStatus ?? MemoryStatus(memory: memoryState)
        guard status.used, memoryEnabled else {
            return "disabled"
        }
        if memoryState.longTerm == nil, let event = backendMemoryEvent {
            return event.badge
        }
        return "\(status.longTermCount) remembered"
    }

    var canCheckBackendHealth: Bool {
        apiMode.usesBackend && AppSettingsStore.effectiveBackendBaseURL(mode: apiMode, lanBaseURL: backendBaseURL) != nil
    }

    var avatarRenderContext: AvatarRenderContext {
        AvatarRenderContext(
            persona: selectedPersona,
            avatarState: avatarState,
            affect: currentAffect,
            activeBodyPart: activeBodyPart
        )
    }

    private let settingsStore: AppSettingsStore
    private let apiClientFactory: AliceAPIClientFactory
    private let voiceOutput: VoiceOutputing
    private var lastUserMessage: String?
    private var dialogueRevision = UUID()
    private var healthRevision = UUID()
    private var idleRevision = UUID()
    private var voiceRevision = UUID()
    private var sendTask: Task<Void, Never>?
    private var healthTask: Task<Void, Never>?
    private var idleTask: Task<Void, Never>?
    private var memoryUpdates: AnyCancellable?
    private var sessionUpdates: AnyCancellable?
    @Published private var isActive = true
    private var isMemoryManagementOpen = false

    var canSendDraft: Bool {
        isActive && !memoryManagement.isMutating && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var canRegenerateReply: Bool { isActive && !isSending && !memoryManagement.isMutating && lastUserMessage != nil }
    private let idleDelayNanoseconds: UInt64

    init(
        settingsStore: AppSettingsStore? = nil,
        apiClientFactory: @escaping AliceAPIClientFactory = ChatViewModel.defaultAPIClientFactory,
        voiceOutput: VoiceOutputing? = nil,
        idleDelayNanoseconds: UInt64 = 900_000_000
    ) {
        let resolvedSettingsStore = settingsStore ?? AppSettingsStore()
        let resolvedPersona = CompanionPersona.find(avatarId: resolvedSettingsStore.selectedAvatarId)
        let resolvedAffect = Affect.default(for: resolvedPersona)
        let resolvedMemory = MemoryState.empty(
            sessionId: resolvedSettingsStore.sessionId,
            avatarId: resolvedPersona.avatarId,
            used: resolvedSettingsStore.memoryEnabled
        )
        let resolvedMemoryStatus = MemoryStatus(memory: resolvedMemory)
        let resolvedAvatarDirective = AvatarDirective(affect: resolvedAffect)

        self.settingsStore = resolvedSettingsStore
        self.apiClientFactory = apiClientFactory
        self.voiceOutput = voiceOutput ?? AVSpeechVoiceOutput()
        self.idleDelayNanoseconds = idleDelayNanoseconds
        personas = CompanionPersona.all
        selectedPersona = resolvedPersona
        draft = ""
        avatarState = .idle
        currentAffect = resolvedAffect
        memoryState = resolvedMemory
        memoryEnabled = resolvedSettingsStore.memoryEnabled
        apiMode = resolvedSettingsStore.apiMode
        companionState = CompanionState(
            status: resolvedSettingsStore.apiMode == .mock ? "mock" : "ready",
            emotion: resolvedAffect.emotion,
            tone: resolvedAffect.tone,
            avatarState: resolvedAvatarDirective.state,
            memoryStatus: resolvedMemoryStatus,
            isMock: resolvedSettingsStore.apiMode == .mock
        )
        avatarDirective = resolvedAvatarDirective
        ttsStatus = resolvedSettingsStore.voiceOutputEnabled ? .notRequested : .disabled
        backendBaseURL = resolvedSettingsStore.backendBaseURL
        isSending = false
        errorMessage = nil
        interactionNote = "Avatar ready"
        healthStatus = resolvedSettingsStore.apiMode == .mock ? .available : .unknown
        activeBodyPart = nil
        avatarRendererPreference = .rive
        voiceOutputEnabled = resolvedSettingsStore.voiceOutputEnabled
        messages = [
            ChatMessage(
                role: .assistant,
                text: "\(resolvedPersona.name) 已进入 iOS 原生体验模式。你可以切换角色、发送消息，并观察 Avatar 状态。",
                personaName: resolvedPersona.name,
                affect: resolvedAffect
            )
        ]
        memoryUpdates = memoryManagement.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        sessionUpdates = resolvedSettingsStore.$sessionId.removeDuplicates().dropFirst().sink { [weak self] session in
            guard let self else { return }
            self.invalidateContext()
            self.resetMemorySummary(session: session)
        }
    }

    func selectPersona(_ persona: CompanionPersona) {
        guard persona != selectedPersona else { return }
        invalidateContext()
        selectedPersona = persona
        settingsStore.selectPersona(persona)
        currentAffect = Affect.default(for: persona)
        avatarState = .idle
        activeBodyPart = nil
        memoryState = .empty(sessionId: sessionId, avatarId: persona.avatarId, used: memoryEnabled)
        avatarDirective = AvatarDirective(affect: currentAffect)
        companionState = CompanionState(
            status: apiMode == .mock ? "mock" : "ready",
            emotion: currentAffect.emotion,
            tone: currentAffect.tone,
            avatarState: avatarDirective.state,
            memoryStatus: MemoryStatus(memory: memoryState),
            isMock: apiMode == .mock
        )
        ttsStatus = voiceOutputEnabled ? .notRequested : .disabled
        interactionNote = "Switched to \(persona.name)"
        messages.append(
            ChatMessage(
                role: .system,
                text: "\(persona.name)：\(persona.summary)",
                personaName: persona.name,
                affect: currentAffect
            )
        )
    }

    deinit {
        sendTask?.cancel()
        healthTask?.cancel()
        idleTask?.cancel()
    }

    func sendDraft() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSendDraft else { return }
        draft = ""
        beginSend(text)
    }

    func regenerateLastReply() {
        guard canRegenerateReply, let lastUserMessage else { return }
        beginSend(lastUserMessage, markAsRegenerate: true)
    }

    // Background/disappearance cancels work; foreground never resends automatically.
    func setActive(_ active: Bool) {
        guard isActive != active else { return }
        isActive = active
        if !active {
            cancelPendingWork()
        } else if isMemoryManagementOpen {
            restoreMemoryManagementAfterForeground()
        }
    }

    private func cancelIdleReturn() {
        idleRevision = UUID()
        idleTask?.cancel()
        idleTask = nil
    }

    private func clearConnectionAccess() {
        if backendAccessToken.isEmpty { resetConnection() }
        else { backendAccessToken = "" } // didSet resets the connection.
    }

    private func resetConnection() {
        invalidateContext()
        resetMemorySummary(session: sessionId)
        healthStatus = apiMode == .mock ? .available : .unknown
        // NOTE: 切离 Mock 或重置连接时清除旧 isMock 标记，避免未发后端请求前误显 backend fallback。
        companionState = CompanionState(
            status: apiMode == .mock ? "mock" : "",
            emotion: companionState.emotion ?? currentAffect.emotion,
            tone: companionState.tone ?? currentAffect.tone,
            avatarState: avatarState,
            memoryStatus: companionState.memoryStatus ?? MemoryStatus(memory: memoryState),
            isMock: apiMode == .mock ? true : nil
        )
    }

    private func resetMemorySummary(session: String) {
        memoryState = .empty(sessionId: session, avatarId: selectedPersona.avatarId, used: memoryEnabled)
        companionState.memoryStatus = MemoryStatus(memory: memoryState)
    }

    private func invalidateContext(preserveMemoryManagement: Bool = false) {
        // Only a successful reply in the current context can be regenerated.
        // Keep the visible transcript independent of this replay permission.
        lastUserMessage = nil
        cancelPendingWork(preserveMemoryManagement: preserveMemoryManagement)
    }

    private func cancelPendingWork(preserveMemoryManagement: Bool = false) {
        if !preserveMemoryManagement { memoryManagement.invalidate() }
        dialogueRevision = UUID()
        healthRevision = UUID()
        sendTask?.cancel()
        sendTask = nil
        healthTask?.cancel()
        healthTask = nil
        cancelIdleReturn()
        voiceOutput.stop()
        isSending = false
        backendDialogueMode = nil
        backendMemoryEvent = nil
        ttsStatus = voiceOutputEnabled ? .notRequested : .disabled
        if healthStatus == .checking { healthStatus = apiMode == .mock ? .available : .unknown }
        setAvatarPlaybackState(.idle, source: "ios_cancelled")
    }

    private func accepts(_ revision: UUID) -> Bool {
        isActive && revision == dialogueRevision && !Task.isCancelled
    }

    func triggerBodyPart(_ bodyPart: BodyPart) {
        guard isActive else { return }
        cancelPendingWork(preserveMemoryManagement: true)
        activeBodyPart = bodyPart
        avatarState = AvatarStateReducer.reduce(current: avatarState, event: .userTappedBodyPart(bodyPart))
        currentAffect = Affect(
            emotion: .happy,
            intensity: 0.5,
            tone: selectedPersona.tone.contains("calm") ? .gentle : .playful,
            reason: "\(bodyPart.rawValue)_tap",
            voice: VoiceAffect(
                style: selectedPersona.defaultVoice.style,
                rate: selectedPersona.defaultVoice.rate,
                pitch: selectedPersona.defaultVoice.pitch
            ),
            motion: MotionAffect(slot: bodyPart.motionSlot, intensity: 0.55)
        )
        interactionNote = "\(bodyPart.motionSlot.rawValue)"
        scheduleIdleReturn()
    }

    func clearLocalTranscript() {
        invalidateContext()
        messages = [
            ChatMessage(
                role: .assistant,
                text: "\(selectedPersona.name) 的本地聊天记录已清空。长期记忆以后端为准。",
                personaName: selectedPersona.name,
                affect: currentAffect
            )
        ]
        errorMessage = nil
        avatarState = .idle
        activeBodyPart = nil
        voiceOutput.stop()
        ttsStatus = voiceOutputEnabled ? .notRequested : .disabled
    }

    func checkBackendHealth() {
        guard isActive else { return }
        healthTask?.cancel()
        let revision = UUID()
        healthRevision = revision
        guard apiMode.usesBackend else { healthStatus = .available; return }
        healthStatus = .checking
        do {
            let client = try makeAPIClient()
            healthTask = Task { [weak self] in
                guard self?.healthRevision == revision, !Task.isCancelled else { return }
                do {
                    let ok = try await client.health()
                    guard let self, self.isActive, self.healthRevision == revision, !Task.isCancelled else { return }
                    self.healthStatus = ok ? .available : .unavailable("Health check failed.")
                    self.healthTask = nil
                } catch {
                    guard let self, self.isActive, self.healthRevision == revision, !Task.isCancelled else { return }
                    self.healthStatus = .unavailable(self.safeErrorMessage(error))
                    self.healthTask = nil
                }
            }
        } catch { healthStatus = .unavailable(safeErrorMessage(error)) }
    }

    private func beginSend(_ text: String, markAsRegenerate: Bool = false) {
        invalidateContext(preserveMemoryManagement: true)
        let revision = dialogueRevision
        isSending = true
        errorMessage = nil
        activeBodyPart = nil
        voiceOutput.stop()
        if voiceOutputEnabled {
            ttsStatus = .notRequested
        }
        avatarState = AvatarStateReducer.reduce(current: avatarState, event: .userSentMessage)
        interactionNote = "Thinking"

        if !markAsRegenerate {
            messages.append(ChatMessage(role: .user, text: text))
        } else {
            messages.append(ChatMessage(role: .system, text: "重新生成上一条输入。"))
        }

        let request = DialogueRequest(
            message: text,
            sessionId: sessionId,
            avatarId: selectedPersona.avatarId,
            provider: backendProvider.rawValue,
            model: backendModel.trimmingCharacters(in: .whitespacesAndNewlines),
            turnId: UUID().uuidString.lowercased(),
            options: .mvpDefaults(avatarId: selectedPersona.avatarId, memoryEnabled: memoryEnabled)
        )

        do {
            let client = try makeAPIClient()
            sendTask = Task { [weak self] in
                guard self?.accepts(revision) == true else { return }
                do {
                    let response = try await client.sendDialogue(request)
                    guard let self, self.accepts(revision) else { return }
                    let shouldSpeak = self.shouldPlayLocalVoice(for: response)
                    self.applyDialogueResponse(response, userText: text, scheduleIdle: !shouldSpeak)
                    self.isSending = false
                    if shouldSpeak { await self.playLocalVoice(for: response, revision: revision) }
                    guard self.accepts(revision) else { return }
                    self.sendTask = nil
                } catch {
                    guard let self, self.accepts(revision) else { return }
                    self.applyDialogueError(error)
                    self.isSending = false
                    self.sendTask = nil
                }
            }
        } catch {
            applyDialogueError(error)
            isSending = false
        }
    }

    private func applyDialogueResponse(_ response: DialogueResponse, userText: String, scheduleIdle: Bool = true) {
        currentAffect = response.affect
        memoryState = response.memory
        backendMemoryEvent = response.memoryEvent
        backendDialogueMode = response.meta.mode
        var directive = response.avatarDirective
        var companion = response.companionState
        if !voiceOutputEnabled {
            // Text-only replies can still convey emotion without activating
            // the waveform or Rive speaking input from a server hint.
            if directive.state == .speaking { directive.state = .reacting }
            if directive.motionSlot == .speaking { directive.motionSlot = .chat }
            directive.lipSync = nil
            if companion.avatarState == .speaking { companion.avatarState = directive.state }
        }
        companionState = companion
        avatarDirective = directive
        ttsStatus = voiceOutputEnabled ? response.ttsStatus : .disabled
        avatarState = AvatarStateReducer.state(for: directive, affect: response.affect)
        interactionNote = directive.motionSlot.rawValue
        if apiMode.usesBackend {
            healthStatus = .available
            if response.meta.isStubResponse {
                errorMessage = response.meta.mode == "llm_fallback_stub"
                    ? "后端已降级为 Stub，本次回复不来自真实模型。"
                    : "后端返回 Stub，本次回复不来自真实模型。"
            }
        }
        messages.append(
            ChatMessage(
                role: .assistant,
                text: response.reply,
                personaName: response.meta.persona?.name ?? selectedPersona.name,
                affect: response.affect
            )
        )
        lastUserMessage = userText
        if scheduleIdle {
            scheduleIdleReturn()
        }
    }

    private func applyDialogueError(_ error: Error) {
        let message = safeErrorMessage(error)
        errorMessage = message
        backendDialogueMode = nil
        if apiMode.usesBackend { healthStatus = .unavailable(message) }
        avatarState = AvatarStateReducer.reduce(current: avatarState, event: .apiError(message))
        currentAffect = Affect(
            emotion: .apologetic,
            intensity: 0.62,
            tone: .gentle,
            reason: "api_error",
            voice: VoiceAffect(style: "soft_gentle", rate: 0.96, pitch: 1.02),
            motion: MotionAffect(slot: .apologize, intensity: 0.5)
        )
        avatarDirective = AvatarDirective(state: .error, motionSlot: .apologize, intensity: 0.5, source: "api_error")
        companionState = CompanionState(
            status: "error",
            emotion: currentAffect.emotion,
            tone: currentAffect.tone,
            avatarState: avatarState,
            memoryStatus: MemoryStatus(memory: memoryState),
            isMock: apiMode == .mock
        )
        ttsStatus = voiceOutputEnabled ? .notRequested : .disabled
        messages.append(
            ChatMessage(
                role: .system,
                text: "对话失败：\(message)",
                personaName: selectedPersona.name,
                affect: currentAffect
            )
        )
        scheduleIdleReturn()
    }

    private func shouldPlayLocalVoice(for response: DialogueResponse) -> Bool {
        voiceOutputEnabled && !response.reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func playLocalVoice(for response: DialogueResponse, revision: UUID) async {
        let playbackRevision = UUID()
        voiceRevision = playbackRevision
        let voiceName = response.affect.voice.style
        let requestedReturn = response.avatarDirective.returnTo ?? .idle
        let returnState: AvatarState = requestedReturn == .speaking ? .idle : requestedReturn
        ttsStatus = .localSpeech(status: "speaking", voice: voiceName)
        setAvatarPlaybackState(
            .speaking,
            intensity: max(response.avatarDirective.intensity, 0.45),
            returnTo: returnState,
            source: "ios_avspeech"
        )

        do {
            try await voiceOutput.speak(response.reply, voice: response.affect.voice, persona: selectedPersona)
            guard accepts(revision), voiceRevision == playbackRevision else { return }
            guard voiceOutputEnabled else {
                ttsStatus = .disabled
                return
            }
            ttsStatus = .localSpeech(status: "completed", voice: voiceName)
        } catch is CancellationError {
            guard accepts(revision), voiceRevision == playbackRevision else { return }
            ttsStatus = voiceOutputEnabled ? .notRequested : .disabled
        } catch {
            guard accepts(revision), voiceRevision == playbackRevision else { return }
            errorMessage = "Voice Output 暂时不可用：\(error.localizedDescription)"
            ttsStatus = .localSpeech(status: "failed", voice: voiceName)
        }

        guard accepts(revision), voiceRevision == playbackRevision, voiceOutputEnabled else { return }
        setAvatarPlaybackState(returnState, intensity: 0.2, source: "ios_avspeech_return")
    }

    private func setAvatarPlaybackState(
        _ state: AvatarState,
        intensity: Double = 0.2,
        returnTo: AvatarState? = .idle,
        source: String
    ) {
        avatarState = state
        activeBodyPart = nil
        interactionNote = state == .speaking ? "Speaking" : "Avatar ready"
        avatarDirective = AvatarDirective(
            state: state,
            motionSlot: state == .speaking ? .speaking : .idle,
            intensity: intensity,
            returnTo: returnTo,
            source: source
        )
        companionState = CompanionState(
            status: companionState.status,
            emotion: companionState.emotion ?? currentAffect.emotion,
            tone: companionState.tone ?? currentAffect.tone,
            avatarState: state,
            memoryStatus: companionState.memoryStatus ?? MemoryStatus(memory: memoryState),
            isMock: companionState.isMock
        )
    }

    private func makeAPIClient() throws -> AliceAPIClienting {
        let token = backendAccessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        return try apiClientFactory(apiMode, backendBaseURL, token.isEmpty ? nil : token)
    }

    func openMemoryManagement() {
        isMemoryManagementOpen = true
        guard isActive else { return }
        guard apiMode.usesBackend else {
            memoryManagement.open(client: nil, sessionID: sessionId, avatarID: selectedPersona.avatarId) { _ in }
            return
        }
        do {
            guard let client = try makeAPIClient() as? AliceMemoryClienting else {
                memoryManagement.showConnectionError("当前连接客户端不支持记忆管理。")
                return
            }
            memoryManagement.open(client: client, sessionID: sessionId, avatarID: selectedPersona.avatarId, onMutation: memoryMutationHandler)
        } catch {
            memoryManagement.showConnectionError("后端地址无效或未填写，请先在 Settings > Connection 中检查。")
        }
    }

    private func restoreMemoryManagementAfterForeground() {
        guard apiMode.usesBackend else {
            memoryManagement.restoreClient(nil, sessionID: sessionId, avatarID: selectedPersona.avatarId, onMutation: memoryMutationHandler)
            return
        }
        do {
            let client = try makeAPIClient() as? AliceMemoryClienting
            memoryManagement.restoreClient(client, sessionID: sessionId, avatarID: selectedPersona.avatarId, onMutation: memoryMutationHandler)
        } catch {
            memoryManagement.showConnectionError("后端地址无效或未填写，请先在 Settings > Connection 中检查。")
        }
    }

    private var memoryMutationHandler: (MemoryMutationResult) -> Void {
        { [weak self] result in
            guard let self else { return }
            if result.historyReset { self.invalidateContext(preserveMemoryManagement: true) }
            // The management list is not model context. Preserve displayed chat,
            // and reset context counters only after confirmed backend mutation.
            self.memoryState.longTerm = LongTermMemory(used: result.longTerm.used, status: result.longTerm.status,
                                                      count: result.longTerm.totalCount ?? result.longTerm.count, items: [])
            if result.historyReset { self.memoryState.turnCount = 0 }
            self.companionState.memoryStatus = MemoryStatus(memory: self.memoryState)
        }
    }

    func closeMemoryManagement() {
        isMemoryManagementOpen = false
        memoryManagement.invalidate()
    }

    private static func defaultAPIClientFactory(mode: AppAPIMode, backendBaseURL: String, accessToken: String?) throws -> AliceAPIClienting {
        switch mode {
        case .mock:
            return AliceAPIClient(mode: .mock)
        case .localhost, .lan, .remote:
            guard let url = AppSettingsStore.effectiveBackendBaseURL(mode: mode, lanBaseURL: backendBaseURL) else {
                throw AliceAPIError.invalidBackendURL
            }
            return AliceAPIClient(mode: .remote(baseURL: url, authToken: accessToken))
        }
    }

    private func safeErrorMessage(_ error: Error) -> String {
        let token = backendAccessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return error.localizedDescription }
        return error.localizedDescription.replacingOccurrences(of: token, with: "[redacted]")
    }

    private func scheduleIdleReturn() {
        cancelIdleReturn()
        let revision = dialogueRevision, idle = idleRevision, delay = idleDelayNanoseconds
        idleTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: delay) } catch { return }
            guard let self, self.accepts(revision), self.idleRevision == idle,
                  !self.isSending, self.ttsStatus.status != "speaking" else { return }
            self.setAvatarPlaybackState(.idle, source: "ios_idle_return")
            self.idleTask = nil
        }
    }
}
