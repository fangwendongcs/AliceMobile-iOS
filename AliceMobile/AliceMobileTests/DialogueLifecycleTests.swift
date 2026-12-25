import Foundation
import Testing
@testable import AliceMobile

@MainActor
struct DialogueLifecycleTests {
    @Test func supersededBeforeStartDoesNotReachClient() async throws {
        let fixture = LifecycleFixture()
        defer { fixture.dispose() }
        let vm = fixture.viewModel
        vm.checkBackendHealth()
        vm.draft = "obsolete"
        vm.sendDraft()
        vm.draft = "current"
        vm.sendDraft()
        try await eventually { fixture.client.requests.contains { $0.message == "current" } }
        await drain()
        #expect(fixture.client.healthCalls == 0)
        #expect(fixture.client.requests.map(\.message) == ["current"])
    }

    @Test func regenerateIsBoundToTheLatestSuccessfulTurn() async throws {
        let fixture = LifecycleFixture()
        defer { fixture.dispose() }
        let vm = fixture.viewModel
        vm.draft = "first"
        vm.sendDraft()
        try await eventually { fixture.client.requests.count == 1 }
        fixture.client.finish(0, reply: "first reply")
        try await eventually { vm.canRegenerateReply }
        vm.regenerateLastReply()
        #expect(!vm.canRegenerateReply)
        try await eventually { fixture.client.requests.count == 2 }
        fixture.client.finish(1, reply: "regenerated")
        try await eventually { vm.messages.last?.text == "regenerated" }
        vm.draft = "second"
        vm.sendDraft()
        try await eventually { fixture.client.requests.count == 3 }
        #expect(!vm.canRegenerateReply)
        fixture.client.pending.removeValue(forKey: 2)?.resume(throwing: AliceAPIError.httpStatus(503))
        try await eventually { !vm.isSending }
        #expect(!vm.canRegenerateReply)
        vm.regenerateLastReply()
        await drain()
        #expect(fixture.client.requests.map(\.message) == ["first", "first", "second"])
    }

    @Test func changingDestinationCannotReplayThePreviousMessage() async throws {
        let changes: [(ChatViewModel) -> Void] = [
            { $0.apiMode = .mock }, { $0.backendBaseURL = "http://fixture.invalid" },
            { $0.backendAccessToken = "synthetic-next" }, { $0.selectPersona(CompanionPersona.all[1]) },
            { $0.backendProvider = .qwen }, { $0.backendModel = "fixture-next" }, { $0.memoryEnabled = false }
        ]
        for change in changes {
            let fixture = LifecycleFixture()
            defer { fixture.dispose() }
            let vm = fixture.viewModel
            vm.draft = "old context"
            vm.sendDraft()
            try await eventually { fixture.client.requests.count == 1 }
            fixture.client.finish(0, reply: "old reply")
            try await eventually { vm.canRegenerateReply }
            change(vm)
            vm.regenerateLastReply()
            await drain()
            #expect(!vm.canRegenerateReply)
            #expect(fixture.client.requests.count == 1)
        }
    }

    @Test func cancelledRemoteCallsDoNotEnterLoaderOrAcceptLateResults() async throws {
        let url = try #require(URL(string: "https://fixture.invalid"))
        var calls = 0
        let client = AliceAPIClient(mode: .remote(baseURL: url, authToken: nil), requestLoader: { request in
            calls += 1
            withUnsafeCurrentTask { $0?.cancel() }
            return (Data(), try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
        })
        let request = DialogueRequest(message: "test", sessionId: "cancel", avatarId: "alice",
                                      options: .mvpDefaults(avatarId: "alice", memoryEnabled: false))
        let operations: [@MainActor () async throws -> Void] = [
            { _ = try await client.health() },
            { _ = try await client.sendDialogue(request) },
            { _ = try await client.fetchMemory(sessionId: "cancel", avatarId: "alice") },
            { _ = try await client.listMemories(sessionId: "cancel", avatarId: "alice", beforeId: nil) }
        ]
        for operation in operations {
            let before = calls
            for cancelledBeforeStart in [true, false] {
                let task = Task { try await operation() }
                if cancelledBeforeStart { task.cancel() }
                do {
                    try await task.value
                    Issue.record("Accepted a cancelled request")
                } catch {
                    #expect(error is CancellationError)
                }
                #expect(calls == before + (cancelledBeforeStart ? 0 : 1))
            }
        }
    }

    @Test func sendingIsSynchronousAndNewDraftReplacesHeldRequest() async throws {
        let fixture = LifecycleFixture()
        defer { fixture.dispose() }
        let vm = fixture.viewModel
        vm.draft = "first"
        vm.sendDraft()
        #expect(vm.isSending)
        try await eventually { fixture.client.requests.count == 1 }
        vm.draft = "second"
        vm.sendDraft()
        try await eventually { fixture.client.requests.count == 2 }
        fixture.client.finish(0, reply: "late first")
        await drain()
        #expect(vm.isSending)
        #expect(!vm.messages.contains { $0.text == "late first" })
        fixture.client.finish(1, reply: "current second")
        try await eventually { vm.messages.last?.text == "current second" }
        #expect(!vm.isSending)
        #expect(fixture.client.cancelledAtReturn == [true, false])
    }

    @Test func personaSwitchAndClearRejectLateResponsesEvenIfTransportIgnoresCancellation() async throws {
        let fixture = LifecycleFixture()
        defer { fixture.dispose() }
        let vm = fixture.viewModel
        vm.draft = "first"
        vm.sendDraft()
        try await eventually { fixture.client.requests.count == 1 }
        vm.selectPersona(CompanionPersona.all[1])
        fixture.client.finish(0, reply: "old persona reply")
        await drain()
        #expect(!vm.isSending)
        #expect(!vm.messages.contains { $0.text == "old persona reply" })
        vm.draft = "second"
        vm.sendDraft()
        try await eventually { fixture.client.requests.count == 2 }
        vm.clearLocalTranscript()
        fixture.client.finish(1, reply: "cleared reply")
        await drain()
        #expect(vm.messages.count == 1)
        #expect(vm.messages.last?.text != "cleared reply")
        #expect(vm.errorMessage == nil)
        #expect(!vm.isSending)
    }

    @Test func configurationChangesAndBackgroundDiscardOldSuccessAndError() async throws {
        let changes: [(ChatViewModel) -> Void] = [
            { $0.apiMode = .mock }, { $0.backendBaseURL = "http://fixture.invalid" },
            { $0.backendAccessToken = "synthetic-new-session" }, { $0.memoryEnabled = false },
            { $0.backendProvider = .qwen }, { $0.backendModel = "fixture-next" }, { $0.setActive(false) }
        ]
        for (index, change) in changes.enumerated() {
            let fixture = LifecycleFixture()
            let vm = fixture.viewModel
            vm.draft = "pending"
            vm.sendDraft()
            try await eventually { fixture.client.requests.count == 1 }
            change(vm)
            if index.isMultiple(of: 2) { fixture.client.finish(0, reply: "stale reply") }
            else { fixture.client.pending.removeValue(forKey: 0)?.resume(throwing: AliceAPIError.httpStatus(503)) }
            await drain()
            #expect(!vm.isSending)
            #expect(vm.errorMessage == nil)
            #expect(!vm.messages.contains { $0.text == "stale reply" || $0.text.contains("503") })
            fixture.dispose()
        }
    }

    @Test func foregroundNeedsExplicitSendAndDoesNotReplay() async throws {
        let fixture = LifecycleFixture()
        defer { fixture.dispose() }
        let vm = fixture.viewModel
        vm.draft = "before background"
        vm.sendDraft()
        try await eventually { fixture.client.requests.count == 1 }
        vm.setActive(false)
        fixture.client.finish(0, reply: "background reply")
        vm.draft = "manual next"
        vm.sendDraft()
        #expect(vm.draft == "manual next")
        vm.setActive(true)
        await drain()
        #expect(fixture.client.requests.count == 1)
        vm.sendDraft()
        #expect(vm.isSending)
        try await eventually { fixture.client.requests.count == 2 }
        fixture.client.finish(1, reply: "foreground reply")
        try await eventually { vm.messages.last?.text == "foreground reply" }
    }

    @Test func lateHealthCannotOverwriteNewBackendState() async throws {
        let fixture = LifecycleFixture()
        defer { fixture.dispose() }
        fixture.client.holdHealth = true
        let vm = fixture.viewModel
        vm.checkBackendHealth()
        #expect(vm.healthStatus == .checking)
        try await eventually { fixture.client.healthPending != nil }
        vm.apiMode = .mock
        fixture.client.healthPending?.resume(throwing: AliceAPIError.httpStatus(503))
        fixture.client.healthPending = nil
        await drain()
        #expect(vm.healthStatus == .available)
    }

    @Test func cancellingRemoteDialogueCancelsURLSessionTransport() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HeldRequestURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let mode = AliceAPIClientMode.remote(baseURL: URL(string: "https://lifecycle.invalid")!, authToken: nil)
        // Tearing down one client must leave the caller's session usable.
        var temporary: AliceAPIClient? = AliceAPIClient(mode: mode, session: session)
        #expect(temporary?.modeLabel == "Remote")
        temporary = nil
        let client = AliceAPIClient(mode: mode, session: session)
        let request = DialogueRequest(message: "synthetic cancellation", sessionId: "lifecycle", avatarId: "alice", provider: "deepseek", model: "", options: .mvpDefaults(avatarId: "alice", memoryEnabled: false))
        let task = Task { try await client.sendDialogue(request) }
        defer { task.cancel() }
        try await eventually { HeldRequestURLProtocol.counts.started == 1 }
        task.cancel()
        do {
            _ = try await task.value
            Issue.record("Cancelled transport returned a dialogue")
        } catch {
            #expect((error as? URLError)?.code == .cancelled || error is CancellationError)
        }
        try await eventually { HeldRequestURLProtocol.counts.stopped == 1 }
    }

    @Test func oldIdleTimerCannotResetNewActionOrNewDialogue() async throws {
        let fixture = LifecycleFixture(idleDelay: 100_000_000)
        defer { fixture.dispose() }
        let vm = fixture.viewModel
        vm.triggerBodyPart(.head)
        try await Task.sleep(nanoseconds: 60_000_000)
        vm.triggerBodyPart(.arm)
        try await Task.sleep(nanoseconds: 60_000_000)
        #expect(vm.activeBodyPart == .arm)
        vm.draft = "thinking"
        vm.sendDraft()
        try await Task.sleep(nanoseconds: 110_000_000)
        #expect(vm.isSending)
        #expect(vm.avatarState == .thinking)
        fixture.client.finish(0, reply: "done")
        try await eventually { vm.messages.last?.text == "done" }
    }

    @Test func oldVoiceCompletionCannotChangeNewTurnOrPersona() async throws {
        let fixture = LifecycleFixture(voiceEnabled: true)
        defer { fixture.dispose() }
        let vm = fixture.viewModel
        vm.draft = "first speech"
        vm.sendDraft()
        try await eventually { fixture.client.requests.count == 1 }
        fixture.client.finish(0, reply: "first spoken")
        try await eventually { fixture.voice.pending.count == 1 }
        vm.draft = "new speech"
        vm.sendDraft()
        fixture.voice.finish(0)
        await drain()
        #expect(vm.isSending)
        #expect(vm.avatarState == .thinking)
        try await eventually { fixture.client.requests.count == 2 }
        fixture.client.finish(1, reply: "new spoken")
        try await eventually { fixture.voice.pending.count == 1 }
        #expect(vm.avatarState == .speaking)
        vm.selectPersona(CompanionPersona.all[1])
        fixture.voice.finish(1)
        await drain()
        #expect(vm.avatarState == .idle)
        #expect(vm.ttsStatus.status == "not_requested")
        #expect(vm.errorMessage == nil)
    }

    @Test func disablingThenReenablingVoiceDoesNotReviveCancelledPlayback() async throws {
        let fixture = LifecycleFixture(voiceEnabled: true)
        defer { fixture.dispose() }
        let vm = fixture.viewModel
        vm.draft = "speech that will be disabled"
        vm.sendDraft()
        try await eventually { fixture.client.requests.count == 1 }
        fixture.client.finish(0, reply: "old spoken")
        try await eventually { fixture.voice.pending.count == 1 }
        vm.voiceOutputEnabled = false
        #expect(vm.ttsStatus == .disabled)
        vm.voiceOutputEnabled = true
        fixture.voice.finish(0)
        await drain()
        #expect(vm.ttsStatus == .notRequested)
        #expect(vm.avatarState == .idle)
        #expect(fixture.voice.count == 1)
    }
}

@MainActor
private final class LifecycleFixture {
    let suite = "AliceLifecycleTests.\(UUID().uuidString)"
    let client = HeldLifecycleClient()
    let voice = LifecycleVoice()
    let defaults: UserDefaults
    let viewModel: ChatViewModel
    init(voiceEnabled: Bool = false, idleDelay: UInt64 = 900_000_000) {
        defaults = UserDefaults(suiteName: suite)!
        let settings = AppSettingsStore(defaults: defaults)
        settings.voiceOutputEnabled = voiceEnabled
        settings.apiMode = .localhost
        let ownedClient = client
        viewModel = ChatViewModel(settingsStore: settings, apiClientFactory: { _, _, _ in ownedClient }, voiceOutput: voice, idleDelayNanoseconds: idleDelay)
    }
    func dispose() {
        viewModel.clearLocalTranscript()
        client.releaseAll()
        voice.releaseAll()
        defaults.removePersistentDomain(forName: suite)
    }
}

@MainActor
private final class HeldLifecycleClient: AliceAPIClienting {
    var modeLabel: String { "held fixture" }
    var requests: [DialogueRequest] = []
    var cancelledAtReturn: [Bool] = []
    var pending: [Int: CheckedContinuation<DialogueResponse, Error>] = [:]
    var holdHealth = false
    var healthCalls = 0
    var healthPending: CheckedContinuation<Bool, Error>?
    func health() async throws -> Bool {
        healthCalls += 1
        if !holdHealth { return true }
        return try await withCheckedThrowingContinuation { healthPending = $0 }
    }
    func fetchMemory(sessionId: String, avatarId: String) async throws -> MemoryState { .empty(sessionId: sessionId, avatarId: avatarId, used: false) }
    func sendDialogue(_ request: DialogueRequest) async throws -> DialogueResponse {
        let index = requests.count
        requests.append(request)
        let response = try await withCheckedThrowingContinuation { pending[index] = $0 }
        cancelledAtReturn.append(Task.isCancelled)
        return response
    }
    func finish(_ index: Int, reply: String) {
        let encoded = try! JSONSerialization.data(withJSONObject: ["reply_text": reply, "meta": ["mode": "llm_only"]])
        pending.removeValue(forKey: index)?.resume(returning: try! JSONDecoder().decode(DialogueResponse.self, from: encoded))
    }
    func releaseAll() {
        for index in Array(pending.keys) { pending.removeValue(forKey: index)?.resume(throwing: CancellationError()) }
        healthPending?.resume(throwing: CancellationError())
        healthPending = nil
    }
}

@MainActor
private final class LifecycleVoice: VoiceOutputing {
    var count = 0
    var pending: [Int: CheckedContinuation<Void, Error>] = [:]
    func speak(_ text: String, voice: VoiceAffect, persona: CompanionPersona) async throws {
        let index = count
        count += 1
        try await withCheckedThrowingContinuation { pending[index] = $0 }
    }
    // Intentionally ignore stop: ViewModel must also guard late third-party callbacks.
    func stop() {}
    func finish(_ index: Int) { pending.removeValue(forKey: index)?.resume() }
    func releaseAll() { for index in Array(pending.keys) { pending.removeValue(forKey: index)?.resume(throwing: CancellationError()) } }
}

@MainActor
private func eventually(_ condition: () -> Bool) async throws {
    for _ in 0..<100 {
        if condition() { return }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    throw NSError(domain: "LifecycleFixtureTimeout", code: 1)
}
@MainActor private func drain() async { for _ in 0..<20 { await Task.yield() } }

// Actual URLSession cancellation with a local protocol fixture; no socket or
// external host is contacted, and a loader closure cannot bypass stopLoading.
private final class HeldRequestURLProtocol: URLProtocol {
    private static let state = LockedRequestCounts()
    static var counts: (started: Int, stopped: Int) { state.counts }
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "lifecycle.invalid" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { Self.state.started() }
    override func stopLoading() { Self.state.stopped() }
}

private final class LockedRequestCounts: @unchecked Sendable {
    private let lock = NSLock()
    private var starts = 0, stops = 0
    var counts: (started: Int, stopped: Int) { lock.withLock { (starts, stops) } }
    func started() { lock.withLock { starts += 1 } }
    func stopped() { lock.withLock { stops += 1 } }
}
