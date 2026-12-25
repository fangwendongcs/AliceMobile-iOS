import AVFoundation
import Foundation
import Testing
@testable import AliceMobile

@MainActor
struct VoiceOutputLifecycleTests {
    @Test func mutedReplyCannotAnimateSpeechFromServerDirective() async throws {
        let suite = "MutedDirective." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettingsStore(defaults: defaults)
        settings.apiMode = .mock
        settings.voiceOutputEnabled = false
        let driver = SpeechDriverFixture()
        let vm = ChatViewModel(settingsStore: settings, voiceOutput: AVSpeechVoiceOutput(synthesizer: driver))
        defer { vm.setActive(false) }
        // The built-in responder returns speaking in both directive and companion state.
        vm.draft = "合成静音测试"
        vm.sendDraft()
        try await waitUntil { !vm.isSending }
        #expect(vm.backendDialogueMode == "ios_mock")
        #expect(vm.ttsStatus == .disabled)
        #expect(driver.spoken.isEmpty)
        #expect(!vm.avatarRenderContext.isSpeaking)
        #expect(vm.companionState.avatarState != .speaking)
        #expect(vm.avatarDirective.state != .speaking)
        #expect(vm.avatarDirective.motionSlot != .speaking)
    }

    @Test func idleDriverWithoutCompletionReleasesAvatarAndAllowsAnotherTurn() async throws {
        let suite = "LostSpeechCallback." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettingsStore(defaults: defaults)
        settings.apiMode = .mock
        settings.voiceOutputEnabled = true
        let driver = SpeechDriverFixture()
        driver.cancelDuringStop = true
        let output = AVSpeechVoiceOutput(synthesizer: driver, startupGrace: .milliseconds(20),
                                         idleCheckInterval: .milliseconds(10))
        let vm = ChatViewModel(settingsStore: settings, voiceOutput: output)
        defer { vm.setActive(false) }
        vm.draft = "合成无回调测试"
        vm.sendDraft()
        try await waitUntil { driver.spoken.count == 1 }
        #expect(vm.avatarRenderContext.isSpeaking)
        let reply = vm.messages.last?.text
        driver.speaking = false
        try await waitUntil { vm.ttsStatus.status == "failed" }
        #expect(!vm.avatarRenderContext.isSpeaking)
        #expect(vm.companionState.avatarState == .idle)
        #expect(vm.messages.last?.text == reply)
        #expect(vm.errorMessage != nil)
        #expect(driver.stops == 1)

        vm.draft = "下一轮"
        vm.sendDraft()
        try await waitUntil { driver.spoken.count == 2 }
        driver.complete(driver.spoken[0], cancelled: false)
        #expect(vm.avatarRenderContext.isSpeaking)
        driver.complete(driver.spoken[1], cancelled: false)
        try await waitUntil { vm.ttsStatus.status == "completed" }
        #expect(!vm.avatarRenderContext.isSpeaking)
        #expect(vm.errorMessage == nil)
        #expect(driver.stops == 1)
    }

    @Test func completionMonitorAllowsActivePausedAndTransientlyIdleSpeech() async throws {
        let driver = SpeechDriverFixture()
        let output = AVSpeechVoiceOutput(synthesizer: driver, startupGrace: .milliseconds(10),
                                         idleCheckInterval: .milliseconds(10))
        let probe = SpeechResultProbe()
        let task = probe.start(output, text: "持续或暂停播音")
        defer { task.cancel(); output.stop() }
        try await waitUntil { driver.spoken.count == 1 }
        try await waitUntil { driver.checks >= 3 }
        #expect(probe.result == nil)
        let idleStart = driver.checks
        // Exactly one idle observation, then paused regardless of scheduler lag.
        driver.speaking = false
        driver.pauseFromCheck = idleStart + 2
        try await waitUntil { driver.checks >= idleStart + 4 }
        #expect(probe.result == nil)
        #expect(driver.stops == 0)
        driver.pauseFromCheck = nil
        driver.speaking = true
        driver.complete(driver.spoken[0], cancelled: false)
        try await waitUntil { probe.succeeded }
        let end = driver.checks
        try await Task.sleep(for: .milliseconds(35))
        #expect(driver.checks == end)
        #expect(driver.stops == 0)
    }

    @Test func oldCompletionCannotFinishReplacementSpeech() async throws {
        let driver = SpeechDriverFixture()
        let output = AVSpeechVoiceOutput(synthesizer: driver)
        let first = SpeechResultProbe(), second = SpeechResultProbe()
        let firstTask = first.start(output, text: "第一条合成测试")
        defer { firstTask.cancel(); output.stop() }
        try await waitUntil { driver.spoken.count == 1 }
        let oldUtterance = driver.spoken[0]

        let secondTask = second.start(output, text: "第二条合成测试")
        defer { secondTask.cancel() }
        try await waitUntil { driver.spoken.count == 2 && first.result != nil }
        #expect(first.wasCancelled)
        #expect(driver.stops == 1)

        driver.complete(oldUtterance, cancelled: true)
        driver.complete(oldUtterance, cancelled: false)
        for _ in 0..<5 { await Task.yield() }
        #expect(second.result == nil)
        driver.complete(driver.spoken[1], cancelled: false)
        try await waitUntil { second.result != nil }
        #expect(second.succeeded)
        // A repeated delegate event must not resume a checked continuation twice.
        driver.complete(driver.spoken[1], cancelled: true)
        output.stop()
        #expect(driver.stops == 1)
    }

    @Test func stopIsIdempotentEvenWithSynchronousDriverCallback() async throws {
        let driver = SpeechDriverFixture()
        driver.cancelDuringStop = true
        let output = AVSpeechVoiceOutput(synthesizer: driver)
        let probe = SpeechResultProbe()
        let task = probe.start(output, text: "停止测试")
        defer { task.cancel(); output.stop() }
        try await waitUntil { driver.spoken.count == 1 }

        output.stop()
        output.stop()
        try await waitUntil { probe.result != nil }
        #expect(probe.wasCancelled)
        #expect(driver.stops == 1)
        driver.complete(driver.spoken[0], cancelled: false)
    }

    @Test func cancellingSpeakTaskStopsDriverAndAllowsNewSpeech() async throws {
        let driver = SpeechDriverFixture()
        let output = AVSpeechVoiceOutput(synthesizer: driver)
        let first = SpeechResultProbe()
        let task = first.start(output, text: "取消任务测试")
        defer { task.cancel(); output.stop() }
        try await waitUntil { driver.spoken.count == 1 }
        task.cancel()
        try await waitUntil { first.result != nil }
        #expect(first.wasCancelled)
        #expect(driver.stops == 1)

        let second = SpeechResultProbe()
        let replacement = second.start(output, text: "取消后重试")
        defer { replacement.cancel() }
        try await waitUntil { driver.spoken.count == 2 }
        driver.complete(driver.spoken[0], cancelled: true)
        #expect(second.result == nil)
        driver.complete(driver.spoken[1], cancelled: false)
        try await waitUntil { second.result != nil }
        #expect(second.succeeded)
    }

    @Test func alreadyCancelledTaskDoesNotInterruptActiveSpeech() async throws {
        let driver = SpeechDriverFixture()
        let output = AVSpeechVoiceOutput(synthesizer: driver)
        let active = SpeechResultProbe()
        let task = active.start(output, text: "保留当前语音")
        defer { task.cancel(); output.stop() }
        try await waitUntil { driver.spoken.count == 1 }

        let cancelled = SpeechResultProbe()
        let cancelledTask = cancelled.start(output, text: "不应播出")
        cancelledTask.cancel()
        try await waitUntil { cancelled.result != nil }
        #expect(cancelled.wasCancelled)
        #expect(driver.spoken.count == 1)
        #expect(driver.stops == 0)
        #expect(active.result == nil)
        driver.complete(driver.spoken[0], cancelled: false)
        try await waitUntil { active.result != nil }
        #expect(active.succeeded)
    }

    @Test func delayedOldTaskCancellationCannotStopReplacementSpeech() async throws {
        let driver = SpeechDriverFixture()
        let output = AVSpeechVoiceOutput(synthesizer: driver)
        let first = SpeechResultProbe(), second = SpeechResultProbe()
        let firstTask = first.start(output, text: "即将被替换的语音")
        defer { firstTask.cancel(); driver.onSpeak = nil; output.stop() }
        try await waitUntil { driver.spoken.count == 1 }

        // Replacement invalidates the old continuation synchronously. Cancel its
        // still-suspended task after the new utterance is installed, so the old
        // cancellation handler reaches the actor while the new speech is active.
        driver.onSpeak = { _ in firstTask.cancel() }
        let secondTask = second.start(output, text: "应继续播放的新语音")
        defer { secondTask.cancel() }
        try await waitUntil { driver.spoken.count == 2 && first.result != nil }
        for _ in 0..<5 { await Task.yield() }
        #expect(first.wasCancelled)
        #expect(driver.stops == 1)
        #expect(second.result == nil)

        driver.complete(driver.spoken[1], cancelled: false)
        try await waitUntil { second.result != nil }
        #expect(second.succeeded)
    }

    @Test func emptyInputDoesNotStartOrInterruptSpeech() async throws {
        let driver = SpeechDriverFixture()
        let output = AVSpeechVoiceOutput(synthesizer: driver)
        let active = SpeechResultProbe()
        let task = active.start(output, text: "正在播放")
        defer { task.cancel(); output.stop() }
        try await waitUntil { driver.spoken.count == 1 }
        await #expect(throws: VoiceOutputError.emptyText) {
            try await output.speak(" \n ", voice: .gentle, persona: .find(avatarId: "alice"))
        }
        #expect(driver.spoken.count == 1)
        #expect(driver.stops == 0)
        #expect(active.result == nil)
        driver.complete(driver.spoken[0], cancelled: false)
        try await waitUntil { active.result != nil }
    }

    @Test func driverCancellationCompletesOnlyMatchingUtterance() async throws {
        let driver = SpeechDriverFixture()
        let output = AVSpeechVoiceOutput(synthesizer: driver)
        let probe = SpeechResultProbe()
        let task = probe.start(output, text: "系统取消测试")
        defer { task.cancel(); output.stop() }
        try await waitUntil { driver.spoken.count == 1 }
        driver.complete(AVSpeechUtterance(string: "无关语音"), cancelled: true)
        #expect(probe.result == nil)
        driver.complete(driver.spoken[0], cancelled: true)
        try await waitUntil { probe.result != nil }
        #expect(probe.wasCancelled)
        #expect(driver.stops == 0)
    }

    @Test func activePlaybackStopsCleanlyOnBackgroundAndInvalidation() async throws {
        let suite = "RT031-BG-SPEECH-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettingsStore(defaults: defaults)
        settings.apiMode = .mock
        settings.voiceOutputEnabled = true
        let driver = SpeechDriverFixture()
        let output = AVSpeechVoiceOutput(synthesizer: driver)
        let vm = ChatViewModel(settingsStore: settings, voiceOutput: output)
        vm.draft = "播放中失活测试"
        vm.sendDraft()
        try await waitUntil { driver.spoken.count == 1 }
        #expect(vm.avatarRenderContext.isSpeaking)
        // 真正播放过程中切后台/退出页面，须立即取消并停止播音，且迟到回调不复活。
        vm.setActive(false)
        #expect(driver.stops == 1)
        #expect(!vm.avatarRenderContext.isSpeaking)
        driver.complete(driver.spoken[0], cancelled: false)
        driver.complete(driver.spoken[0], cancelled: true)
        for _ in 0..<5 { await Task.yield() }
        #expect(!vm.avatarRenderContext.isSpeaking)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        try #require(condition(), "Speech fixture failed to settle within 500 ms")
    }
}

@MainActor
private final class SpeechDriverFixture: SpeechSynthesizing {
    var checks = 0
    var speaking = false
    var pauseFromCheck: Int?
    var isSpeaking: Bool {
        checks += 1
        return speaking
    }
    var isPaused: Bool { pauseFromCheck.map { checks >= $0 } ?? false }
    var onCompletion: ((AVSpeechUtterance, Bool) -> Void)?
    var onSpeak: ((AVSpeechUtterance) -> Void)?
    var spoken: [AVSpeechUtterance] = []
    var stops = 0
    var cancelDuringStop = false

    func speak(_ utterance: AVSpeechUtterance) {
        speaking = true
        spoken.append(utterance)
        onSpeak?(utterance)
    }
    func stop() {
        speaking = false
        stops += 1
        if cancelDuringStop, let utterance = spoken.last { complete(utterance, cancelled: true) }
    }
    func complete(_ utterance: AVSpeechUtterance, cancelled: Bool) { onCompletion?(utterance, cancelled) }
}

@MainActor
private final class SpeechResultProbe {
    var result: Result<Void, Error>?
    var succeeded: Bool { if case .success? = result { return true }; return false }
    var wasCancelled: Bool { if case .failure(let error)? = result { return error is CancellationError }; return false }

    func start(_ output: AVSpeechVoiceOutput, text: String) -> Task<Void, Never> {
        Task { @MainActor in
            do {
                try await output.speak(text, voice: .gentle, persona: .find(avatarId: "alice"))
                result = .success(())
            } catch { result = .failure(error) }
        }
    }
}
