import Foundation

protocol AliceAPIClienting {
    var modeLabel: String { get }

    func health() async throws -> Bool
    func sendDialogue(_ request: DialogueRequest) async throws -> DialogueResponse
    func fetchMemory(sessionId: String, avatarId: String) async throws -> MemoryState
}

protocol AliceMemoryClienting {
    func listMemories(sessionId: String, avatarId: String, beforeId: String?) async throws -> MemoryManagementPage
    // A nil content means forgetting this item; an empty string is an invalid edit.
    func mutateMemory(id: Int, sessionId: String, avatarId: String, expectedVersion: String, content: String?) async throws -> MemoryMutationResult
}

enum AliceAPIClientMode {
    case mock
    case remote(baseURL: URL, authToken: String?)
}

struct APIEnvelope<T: Decodable>: Decodable {
    var ok: Bool
    var data: T?
    var error: APIErrorEnvelope?
}

struct APIErrorEnvelope: Decodable {
    var code: String?
    var message: String?
}

enum AliceAPIError: LocalizedError, Equatable {
    case invalidResponse
    case httpStatus(Int)
    case httpFailure(status: Int, code: String?)
    case invalidAccessToken
    case backend(code: String?, message: String)
    case missingData
    case invalidBackendURL
    case memoryManagementUnavailable
    case invalidMemoryInput

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "后端响应格式不可用。"
        case .httpStatus(let status):
            return "后端 HTTP 状态异常：\(status)。"
        case .httpFailure(let status, let code):
            let suffix = code.map { ": " + $0 } ?? ""
            return "后端请求被拒绝（HTTP \(status)\(suffix)）。"
        case .invalidAccessToken:
            return "访问凭据格式不可用，请重新输入。"
        case .backend(_, let message):
            return message
        case .missingData:
            return "后端没有返回可用数据。"
        case .invalidBackendURL:
            return "后端地址不可用，请检查 Base URL。"
        case .memoryManagementUnavailable:
            return "当前模式不支持管理共享记忆，请连接后端。"
        case .invalidMemoryInput:
            return "记忆操作参数不可用，请刷新条目并检查内容。"
        }
    }
}

struct AliceAPIResponseDecoder {
    static func decodeDialogue(data: Data, decoder: JSONDecoder = JSONDecoder()) throws -> DialogueResponse {
        let shape = try decoder.decode(ResponseShape.self, from: data)
        if shape.ok != nil {
            let envelope = try decoder.decode(APIEnvelope<DialogueResponse>.self, from: data)
            guard envelope.ok else {
                throw AliceAPIError.backend(
                    code: envelope.error?.code,
                    message: envelope.error?.message ?? "对话接口返回失败。"
                )
            }
            guard let response = envelope.data else {
                throw AliceAPIError.missingData
            }
            return response
        }

        return try decoder.decode(DialogueResponse.self, from: data)
    }
}

private struct ResponseShape: Decodable { var ok: Bool? }
private struct ErrorResponse: Decodable { var error: APIErrorEnvelope? }

typealias AliceRequestLoader = (URLRequest) async throws -> (Data, URLResponse)

final class AliceAPIClient: AliceAPIClienting, AliceMemoryClienting {
    private let mode: AliceAPIClientMode
    private let requestLoader: AliceRequestLoader?
    private let ownedSession: URLSession?
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let mockResponder = MockDialogueResponder()

    var modeLabel: String {
        switch mode {
        case .mock:
            return "Mock"
        case .remote:
            return "Remote"
        }
    }

    init(mode: AliceAPIClientMode = .mock, session: URLSession? = nil, requestLoader: AliceRequestLoader? = nil) {
        self.mode = mode
        self.requestLoader = requestLoader ?? session.map { injected in
            { try await injected.data(for: $0) }
        }
        if case .remote = mode, self.requestLoader == nil {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.httpShouldSetCookies = false
            configuration.urlCredentialStorage = nil
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            ownedSession = URLSession(configuration: configuration, delegate: RefuseRedirectDelegate(), delegateQueue: nil)
        } else {
            ownedSession = nil
        }
        encoder = JSONEncoder()
        decoder = JSONDecoder()
    }

    deinit {
        // The caller remains responsible for any injected session.
        ownedSession?.invalidateAndCancel()
    }

    private func load(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try Task.checkCancellation()
        let response: (Data, URLResponse)
        if let requestLoader {
            response = try await requestLoader(request)
        } else if let ownedSession {
            response = try await ownedSession.data(for: request)
        } else {
            throw AliceAPIError.invalidResponse
        }
        try Task.checkCancellation()
        return response
    }

    func health() async throws -> Bool {
        switch mode {
        case .mock:
            return true
        case .remote(let baseURL, _):
            var request = URLRequest(url: baseURL.appendingPathComponent("api").appendingPathComponent("health"))
            request.httpMethod = "GET"
            let (_, response) = try await load(request)
            guard let httpResponse = response as? HTTPURLResponse else {
                throw AliceAPIError.invalidResponse
            }
            return (200..<300).contains(httpResponse.statusCode)
        }
    }

    func sendDialogue(_ request: DialogueRequest) async throws -> DialogueResponse {
        switch mode {
        case .mock:
            return try await mockResponder.respond(to: request)
        case .remote(let baseURL, let authToken):
            return try await postDialogue(request, baseURL: baseURL, authToken: authToken)
        }
    }

    func fetchMemory(sessionId: String, avatarId: String) async throws -> MemoryState {
        switch mode {
        case .mock:
            return .empty(sessionId: sessionId, avatarId: avatarId, used: true)
        case .remote(let baseURL, let authToken):
            var components = URLComponents(url: baseURL.appendingPathComponent("api").appendingPathComponent("memory"), resolvingAgainstBaseURL: false)
            components?.queryItems = [
                URLQueryItem(name: "sessionId", value: sessionId),
                URLQueryItem(name: "avatarId", value: avatarId),
                URLQueryItem(name: "limit", value: "20")
            ]
            guard let url = components?.url else {
                throw AliceAPIError.invalidResponse
            }
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            try applyAuthHeader(authToken, to: &request)
            let (data, response) = try await load(request)
            try validate(data: data, response: response)
            let envelope = try decoder.decode(APIEnvelope<MemoryEnvelope>.self, from: data)
            guard envelope.ok else {
                throw AliceAPIError.backend(
                    code: envelope.error?.code,
                    message: "记忆接口返回失败。"
                )
            }
            guard let memory = envelope.data else { throw AliceAPIError.missingData }
            return memory.memoryState(sessionId: sessionId, avatarId: avatarId)
        }
    }

    func listMemories(sessionId: String, avatarId: String, beforeId: String?) async throws -> MemoryManagementPage {
        guard case .remote(let baseURL, let token) = mode else { throw AliceAPIError.memoryManagementUnavailable }
        guard !sessionId.isEmpty, !avatarId.isEmpty,
              beforeId.map(MemoryWireValidation.validCursor) ?? true else { throw AliceAPIError.invalidMemoryInput }
        var components = URLComponents(url: baseURL.appendingPathComponent("api/memory"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "sessionId", value: sessionId),
                                  URLQueryItem(name: "avatarId", value: avatarId),
                                  URLQueryItem(name: "limit", value: "20")]
        if let beforeId { components?.queryItems?.append(URLQueryItem(name: "beforeId", value: beforeId)) }
        guard let url = components?.url else { throw AliceAPIError.invalidBackendURL }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        let page: MemoryManagementPage = try await requestMemory(request, authToken: token)
        guard page.sessionId == sessionId, page.avatarId == avatarId else { throw AliceAPIError.invalidResponse }
        return page
    }

    func mutateMemory(id: Int, sessionId: String, avatarId: String, expectedVersion: String, content: String?) async throws -> MemoryMutationResult {
        guard case .remote(let baseURL, let token) = mode else { throw AliceAPIError.memoryManagementUnavailable }
        guard MemoryWireValidation.validID(id), MemoryWireValidation.validVersion(expectedVersion),
              !sessionId.isEmpty, !avatarId.isEmpty else { throw AliceAPIError.invalidMemoryInput }
        let trimmed = content?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmed, trimmed.isEmpty || trimmed.utf16.count > 240 { throw AliceAPIError.invalidMemoryInput }
        var request = URLRequest(url: baseURL.appendingPathComponent("api/memory").appendingPathComponent(String(id)))
        request.httpMethod = content == nil ? "DELETE" : "PATCH"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try encoder.encode(MemoryMutationBody(sessionId: sessionId, avatarId: avatarId, expectedVersion: expectedVersion, content: trimmed))
        guard (request.httpBody?.count ?? 0) <= 8192 else { throw AliceAPIError.invalidMemoryInput }
        let result: MemoryMutationResult = try await requestMemory(request, authToken: token)
        guard result.longTerm.items.allSatisfy({ $0.avatarId == avatarId }),
              result.item.map({ $0.avatarId == avatarId && $0.id == id }) ?? true,
              content == nil ? result.deleted == true : result.item != nil else { throw AliceAPIError.invalidResponse }
        return result
    }

    private func requestMemory<T: Decodable>(_ original: URLRequest, authToken: String?) async throws -> T {
        var request = original
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        try applyAuthHeader(authToken, to: &request)
        let (data, response) = try await load(request)
        try validate(data: data, response: response)
        do {
            let envelope = try decoder.decode(APIEnvelope<T>.self, from: data)
            guard envelope.ok else { throw AliceAPIError.backend(code: safeErrorCode(envelope.error?.code), message: "记忆接口返回失败。") }
            guard let value = envelope.data else { throw AliceAPIError.missingData }
            return value
        } catch let error as AliceAPIError { throw error }
        catch { throw AliceAPIError.invalidResponse }
    }

    private func postDialogue(_ requestBody: DialogueRequest, baseURL: URL, authToken: String?) async throws -> DialogueResponse {
        var request = URLRequest(url: baseURL.appendingPathComponent("api").appendingPathComponent("dialogue"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 30
        request.httpBody = try encoder.encode(requestBody)
        try applyAuthHeader(authToken, to: &request)

        let (data, response) = try await load(request)
        try validate(data: data, response: response)

        do {
            return try AliceAPIResponseDecoder.decodeDialogue(data: data, decoder: decoder)
        } catch AliceAPIError.backend(let code, _) {
            // Server error text is not trusted to exclude credentials or upstream details.
            throw AliceAPIError.backend(code: safeErrorCode(code), message: "对话接口返回失败。")
        }
    }

    private func validate(data: Data, response: URLResponse) throws {
        guard let httpResponse = response as? HTTPURLResponse else {
            throw AliceAPIError.invalidResponse
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            let code = (try? decoder.decode(ErrorResponse.self, from: data))?.error?.code
            if let code = safeErrorCode(code) {
                throw AliceAPIError.httpFailure(status: httpResponse.statusCode, code: code)
            }
            throw AliceAPIError.httpStatus(httpResponse.statusCode)
        }
    }

    private func safeErrorCode(_ value: String?) -> String? {
        guard let value, value.range(of: "^[A-Z][A-Z0-9_]{0,63}$", options: .regularExpression) != nil else { return nil }
        return value
    }

    private func applyAuthHeader(_ token: String?, to request: inout URLRequest) throws {
        guard let token else { return }
        let value = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        guard value.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw AliceAPIError.invalidAccessToken
        }
        request.setValue("Bearer \(value)", forHTTPHeaderField: "Authorization")
    }

}

private struct MemoryMutationBody: Encodable {
    var sessionId: String
    var avatarId: String
    var expectedVersion: String
    var content: String?
}

// A backend redirect must not forward an in-memory access token to another URL.
private final class RefuseRedirectDelegate: NSObject, URLSessionTaskDelegate {
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private struct MemoryEnvelope: Decodable {
    var sessionId: String?
    var avatarId: String?
    var longTerm: MemoryListPayload

    func memoryState(sessionId fallbackSessionId: String, avatarId fallbackAvatarId: String) -> MemoryState {
        MemoryState(
            used: longTerm.used,
            status: longTerm.status,
            sessionId: sessionId ?? fallbackSessionId,
            avatarId: avatarId ?? fallbackAvatarId,
            turnCount: nil,
            maxTurns: 6,
            longTerm: LongTermMemory(used: longTerm.used, status: longTerm.status, count: longTerm.count, items: longTerm.items),
            longTermWrite: nil
        )
    }
}

private struct MemoryListPayload: Decodable {
    var used: Bool
    var status: String
    var count: Int
    var items: [MemoryItem]
}

private final class MockDialogueResponder {
    func respond(to request: DialogueRequest) async throws -> DialogueResponse {
        try await Task.sleep(nanoseconds: 240_000_000)

        let persona = CompanionPersona.find(avatarId: request.avatarId)
        let memory = MemoryState.empty(
            sessionId: request.sessionId,
            avatarId: persona.avatarId,
            used: request.options.useMemory
        )
        let memoryStatus = MemoryStatus(memory: memory)
        let affect = Affect(
            emotion: .warm,
            intensity: 0.42,
            tone: .gentle,
            reason: "mock_contract",
            voice: VoiceAffect(style: "gentle", rate: 1.02, pitch: 1.1),
            motion: MotionAffect(slot: .speaking, intensity: 0.42)
        )
        let avatarDirective = AvatarDirective(
            state: .speaking,
            motionSlot: .speaking,
            intensity: 0.42,
            durationMs: 900,
            returnTo: .idle,
            source: "mock_contract"
        )

        return DialogueResponse(
            reply: "\(persona.name) 已通过 Alice Core mock contract 返回：当前 iOS 只展示 reply、emotion、tone、avatar_state 和 memory 状态。",
            sources: [],
            memory: memory,
            rag: .disabled,
            workflow: .disabled,
            affect: affect,
            meta: DialogueMeta(
                mode: "ios_mock",
                orchestration: "mock_pipeline",
                steps: StepMeta(memory: memory.status, rag: "disabled", workflow: "disabled"),
                persona: PersonaMeta(persona: persona),
                provider: "stub",
                model: "stub",
                note: "iOS MVP mock mode only. No real backend call was made."
            ),
            companionState: CompanionState(
                status: "mock",
                emotion: affect.emotion,
                tone: affect.tone,
                avatarState: avatarDirective.state,
                memoryStatus: memoryStatus,
                isMock: true
            ),
            avatarDirective: avatarDirective,
            memoryStatus: memoryStatus,
            ttsStatus: .notRequested
        )
    }
}
