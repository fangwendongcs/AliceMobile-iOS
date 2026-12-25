import AVFoundation
import Foundation

@MainActor
protocol VoiceOutputing: AnyObject {
    func speak(_ text: String, voice: VoiceAffect, persona: CompanionPersona) async throws
    func stop()
}

enum VoiceOutputError: LocalizedError, Equatable {
    case emptyText
    case playbackUnconfirmed

    var errorDescription: String? {
        switch self {
        case .emptyText:
            return "没有可播放的语音文本。"
        case .playbackUnconfirmed:
            return "未收到系统播音结束通知，文字回复已保留。"
        }
    }
}

@MainActor
protocol SpeechSynthesizing: AnyObject {
    var onCompletion: ((AVSpeechUtterance, Bool) -> Void)? { get set }
    var isSpeaking: Bool { get }
    var isPaused: Bool { get }
    func speak(_ utterance: AVSpeechUtterance)
    func stop()
}

@MainActor
final class AVSpeechVoiceOutput: VoiceOutputing {
    private struct Playback {
        let id: UUID
        let utterance: AVSpeechUtterance
        let continuation: CheckedContinuation<Void, Error>
        let monitor: Task<Void, Never>
    }

    private let synthesizer: SpeechSynthesizing
    private let startupGrace: Duration
    private let idleCheckInterval: Duration
    private var playback: Playback?
    #if os(iOS)
    private var interruptionObserver: NSObjectProtocol?
    #endif

    init(synthesizer: SpeechSynthesizing? = nil, startupGrace: Duration = .seconds(5),
         idleCheckInterval: Duration = .seconds(1)) {
        self.synthesizer = synthesizer ?? NativeSpeechSynthesizer()
        self.startupGrace = startupGrace
        self.idleCheckInterval = idleCheckInterval
        self.synthesizer.onCompletion = { [weak self] utterance, cancelled in
            self?.complete(utterance, cancelled: cancelled)
        }
        #if os(iOS)
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            guard rawType == AVAudioSession.InterruptionType.began.rawValue else { return }
            Task { @MainActor [weak self] in
                self?.stop()
            }
        }
        #endif
    }

    deinit {
        #if os(iOS)
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
        #endif
    }

    func speak(_ text: String, voice: VoiceAffect, persona: CompanionPersona) async throws {
        try Task.checkCancellation()
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw VoiceOutputError.emptyText
        }
        stop()

        let id = UUID()
        let utterance = AVSpeechUtterance(string: trimmed)
        utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        utterance.rate = clampedRate(voice.rate, persona: persona)
        utterance.pitchMultiplier = min(max(Float(voice.pitch), 0.55), 1.8)
        utterance.volume = 1

        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                playback = Playback(id: id, utterance: utterance, continuation: continuation,
                                    monitor: monitorCompletion(id: id))
                synthesizer.speak(utterance)
            }
            try Task.checkCancellation()
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancelPlayback(id: id)
            }
        }
    }

    func stop() {
        interrupt(with: CancellationError())
    }

    // Only recover a missing delegate callback after two idle observations.
    // Never impose a duration limit on an active or paused utterance.
    private func monitorCompletion(id: UUID) -> Task<Void, Never> {
        Task { @MainActor [weak self, startupGrace, idleCheckInterval] in
            var delay = startupGrace
            var previouslyIdle = false
            while !Task.isCancelled {
                do { try await Task.sleep(for: delay) } catch { return }
                guard let self, self.playback?.id == id else { return }
                let idle = !self.synthesizer.isSpeaking && !self.synthesizer.isPaused
                if idle && previouslyIdle {
                    self.interrupt(with: VoiceOutputError.playbackUnconfirmed)
                    return
                }
                previouslyIdle = idle
                delay = idleCheckInterval
            }
        }
    }

    private func interrupt(with error: Error) {
        guard let current = playback else { return }
        // Invalidate before asking the driver to stop: it may report cancellation
        // immediately or deliver it after another utterance has already started.
        playback = nil
        current.monitor.cancel()
        current.continuation.resume(throwing: error)
        synthesizer.stop()
    }

    private func cancelPlayback(id: UUID) {
        guard playback?.id == id else { return }
        stop()
    }

    private func complete(_ utterance: AVSpeechUtterance, cancelled: Bool) {
        guard let current = playback, current.utterance === utterance else { return }
        playback = nil
        current.monitor.cancel()
        if cancelled { current.continuation.resume(throwing: CancellationError()) }
        else { current.continuation.resume() }
    }

    private func clampedRate(_ rate: Double, persona: CompanionPersona) -> Float {
        let personaAdjustment: Double
        switch persona.avatarId {
        case "osa_shiro":
            personaAdjustment = 0.92
        case "osa_wambo":
            personaAdjustment = 1.08
        default:
            personaAdjustment = 1.0
        }

        let preferred = AVSpeechUtteranceDefaultSpeechRate * Float(rate * personaAdjustment)
        return min(max(preferred, AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
    }
}

@MainActor
private final class NativeSpeechSynthesizer: NSObject, SpeechSynthesizing, AVSpeechSynthesizerDelegate {
    private let synthesizer = AVSpeechSynthesizer()
    var isSpeaking: Bool { synthesizer.isSpeaking }
    var isPaused: Bool { synthesizer.isPaused }
    var onCompletion: ((AVSpeechUtterance, Bool) -> Void)?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func speak(_ utterance: AVSpeechUtterance) { synthesizer.speak(utterance) }
    func stop() { synthesizer.stopSpeaking(at: .immediate) }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in self?.onCompletion?(utterance, false) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in self?.onCompletion?(utterance, true) }
    }
}
