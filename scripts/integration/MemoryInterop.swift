import Foundation

private struct InteropFailure: Error { let code: String }

private final class FixtureRedirectGuard: NSObject, URLSessionTaskDelegate {
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask,
                                willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                                completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@main
struct MemoryInterop {
    @MainActor static func require(_ value: Bool, _ code: String) throws {
        if !value { throw InteropFailure(code: code) }
    }

    private static func isolatedSession(headers: [String: String] = [:]) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpAdditionalHeaders = headers
        configuration.timeoutIntervalForResource = 10
        return URLSession(configuration: configuration, delegate: FixtureRedirectGuard(), delegateQueue: nil)
    }

    // Ordinary Alice servers can also be healthy on loopback. Only the test
    // launcher marks this response, before any access string or write is sent.
    private static func requireFixture(_ url: URL, marker: String = "web-dialogue-v1") async throws {
        let session = isolatedSession()
        defer { session.invalidateAndCancel() }
        let endpoint = url.appendingPathComponent("api").appendingPathComponent("health")
        let (_, response) = try await session.data(from: endpoint)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              http.value(forHTTPHeaderField: "X-Alice-Test-Fixture") == marker else {
            throw InteropFailure(code: "ISOLATED_FIXTURE_REQUIRED")
        }
    }

    // Exercise the production transport without the probe's delegate or a
    // request loader. The launcher controls both redirect destinations.
    private static func checkTransport(_ client: AliceAPIClient) async throws {
        let dialogue = DialogueRequest(message: "合成传输检查", sessionId: "transport", avatarId: "alice",
                                       provider: "custom", model: "fixture",
                                       options: .mvpDefaults(avatarId: "alice", memoryEnabled: false))
        let version = "v1-" + String(repeating: "a", count: 64)
        let operations: [@MainActor () async throws -> Void] = [
            { _ = try await client.sendDialogue(dialogue) },
            { _ = try await client.fetchMemory(sessionId: "transport", avatarId: "alice") },
            { _ = try await client.listMemories(sessionId: "transport", avatarId: "alice", beforeId: "2") },
            { _ = try await client.mutateMemory(id: 1, sessionId: "transport", avatarId: "alice",
                                                expectedVersion: version, content: "合成更正") },
            { _ = try await client.mutateMemory(id: 1, sessionId: "transport", avatarId: "alice",
                                                expectedVersion: version, content: nil) }
        ]
        for status in [301, 302, 303, 307, 308] {
            for _ in 0..<2 { // Relative destination, then another loopback port.
                try require(try await !client.health(), "HEALTH_FOLLOWED_REDIRECT")
                for operation in operations {
                    do {
                        try await operation()
                        throw InteropFailure(code: "REDIRECT_ACCEPTED")
                    } catch let error as AliceAPIError {
                        try require(error == .httpStatus(status), "WRONG_REDIRECT_STATUS")
                    }
                }
            }
        }

        let task = Task { try await client.sendDialogue(dialogue) }
        defer { task.cancel() }
        try require(try await client.health(), "BODY_NOT_STARTED")
        task.cancel()
        do {
            _ = try await task.value
            throw InteropFailure(code: "CANCELLED_DIALOGUE_RETURNED")
        } catch is CancellationError {
        } catch let error as URLError where error.code == .cancelled {}
        try require(try await client.health(), "SOCKET_NOT_CLOSED")
        let recovered = try await client.sendDialogue(dialogue)
        try require(recovered.reply == "synthetic recovery" && recovered.meta.mode == "llm_only"
                    && recovered.meta.provider == "custom" && recovered.meta.model == "fixture", "RECOVERY_FAILED")
    }

    @MainActor static func main() async {
        var stage = "CONFIG"
        do {
            guard let raw = ProcessInfo.processInfo.environment["ALICE_ISOLATED_BASE_URL"],
                  let url = URL(string: raw), let port = url.port, (1...65535).contains(port),
                  raw == "http://127.0.0.1:\(port)" || raw == "http://127.0.0.1:\(port)/" else {
                throw InteropFailure(code: "FIXTURE_URL_REQUIRED")
            }
            stage = "FIXTURE_CHECK"
            // Publicly documented synthetic fixture access string, never a user token.
            let access = "alice-isolated-browser-fixture"
            if let marker = ProcessInfo.processInfo.environment["ALICE_TRANSPORT_FIXTURE"] {
                try require(marker.hasPrefix("transport-v1-"), "TRANSPORT_FIXTURE_REQUIRED")
                try await requireFixture(url, marker: marker)
                stage = "TRANSPORT"
                try await checkTransport(AliceAPIClient(mode: .remote(baseURL: url, authToken: access)))
                return
            }
            try await requireFixture(url)
            let client = AliceAPIClient(mode: .remote(baseURL: url, authToken: access))
            stage = "HEALTH"
            try require(try await client.health(), "HEALTH_UNAVAILABLE")
            stage = "CANONICAL_DIALOGUE"
            let reply = try await client.sendDialogue(DialogueRequest(message: "合成契约检查", sessionId: "ios-fixture", avatarId: "alice", provider: "stub", model: "stub", options: .mvpDefaults(avatarId: "alice", memoryEnabled: true)))
            try require(reply.contract?.version == "dialogue.v1" && reply.meta.mode == "llm_stub" && !reply.reply.isEmpty, "CANONICAL_STUB_CONTRACT")

            let webSeed = "我的合成互操作旅行目标是苏州"
            stage = "LIST_WEB_SEED"
            let page = try await client.listMemories(sessionId: "ios-fixture", avatarId: "alice", beforeId: nil)
            guard let item = page.longTerm.items.first(where: { $0.content == webSeed }) else { throw InteropFailure(code: "WEB_SEED_NOT_FOUND") }
            try require(item.sessionId == "web-fixture", "WEB_SOURCE_NOT_PRESERVED")
            let other = try await client.listMemories(sessionId: "ios-fixture", avatarId: "osa_shiro", beforeId: nil)
            try require(!other.longTerm.items.contains(where: { $0.id == item.id }), "CROSS_AVATAR_LEAK")
            stage = "SWIFT_CORRECTION"
            let corrected = try await client.mutateMemory(id: item.id, sessionId: "ios-fixture", avatarId: "alice", expectedVersion: item.version, content: "我的合成互操作旅行目标是杭州")
            guard let updated = corrected.item else { throw InteropFailure(code: "CORRECTION_ITEM_MISSING") }
            try require(corrected.historyReset && updated.version != item.version, "CORRECTION_VERSION_RESET")

            print("AL16_HTTP_AWAIT_WEB_UPDATE: Swift correction committed; use Web ApiClient to verify and change this item again, then enter continue.")
            fflush(stdout)
            guard readLine() == "continue" else { throw InteropFailure(code: "WEB_PHASE_NOT_CONFIRMED") }
            // The original fixture may have timed out during the operator pause.
            stage = "FIXTURE_RECHECK"
            try await requireFixture(url)
            stage = "STALE_WRITE"
            do {
                _ = try await client.mutateMemory(id: item.id, sessionId: "ios-fixture", avatarId: "alice", expectedVersion: updated.version, content: "旧版本合成覆盖尝试")
                throw InteropFailure(code: "STALE_WRITE_ACCEPTED")
            } catch let error as AliceAPIError {
                switch error {
                case .httpStatus(409), .httpFailure(status: 409, code: _): break
                default: throw InteropFailure(code: "EXPECTED_409")
                }
            }
            let fresh = try await client.listMemories(sessionId: "ios-fixture", avatarId: "alice", beforeId: nil)
            guard let latest = fresh.longTerm.items.first(where: { $0.id == item.id }) else { throw InteropFailure(code: "FRESH_ITEM_MISSING") }
            try require(latest.content == "我的合成互操作旅行目标是南京", "WEB_CORRECTION_NOT_OBSERVED")
            stage = "FORGET"
            let forgotten = try await client.mutateMemory(id: latest.id, sessionId: "ios-fixture", avatarId: "alice", expectedVersion: latest.version, content: nil)
            try require(forgotten.deleted == true && forgotten.historyReset, "FORGET_FAILED")
            let repeated = try await client.mutateMemory(id: latest.id, sessionId: "ios-fixture", avatarId: "alice", expectedVersion: latest.version, content: nil)
            try require(repeated.unchanged == true && !repeated.historyReset, "FORGET_NOT_IDEMPOTENT")

            // Generate only synthetic Stub dialogues, never LLM/TTS/provider work.
            stage = "PAGINATION_SEED"
            for index in 1...22 {
                let response = try await client.sendDialogue(DialogueRequest(message: "请记住：我的合成分页项目编号是\(index)", sessionId: "ios-fixture", avatarId: "alice", provider: "stub", model: "stub", options: .mvpDefaults(avatarId: "alice", memoryEnabled: true)))
                try require(response.meta.mode == "llm_stub", "NON_STUB_RESPONSE")
            }
            var allIDs = Set<Int>(), cursor: String?, pages = 0
            stage = "PAGINATION_READ"
            repeat {
                let part = try await client.listMemories(sessionId: "ios-fixture", avatarId: "alice", beforeId: cursor)
                try require(part.longTerm.items.allSatisfy { allIDs.insert($0.id).inserted }, "PAGINATION_DUPLICATE")
                pages += 1
                cursor = part.longTerm.nextCursor
                try require(pages <= 10, "PAGINATION_NOT_BOUNDED")
            } while cursor != nil
            try require(pages >= 2 && allIDs.count >= 22 && !allIDs.contains(latest.id), "PAGINATION_OR_FORGET")

            stage = "ACCESS_ERRORS"
            for token in [nil, "synthetic-invalid-access"] as [String?] {
                let unauthenticated = AliceAPIClient(mode: .remote(baseURL: url, authToken: token))
                do {
                    _ = try await unauthenticated.listMemories(sessionId: "ios-fixture", avatarId: "alice", beforeId: nil)
                    throw InteropFailure(code: "UNAUTHENTICATED_ACCEPTED")
                } catch let error as AliceAPIError {
                    switch error {
                    case .httpStatus(401), .httpFailure(status: 401, code: _): break
                    default: throw InteropFailure(code: "EXPECTED_401")
                    }
                }
            }
            let deniedSession = isolatedSession(headers: ["Origin": "https://synthetic-disallowed.invalid"])
            defer { deniedSession.invalidateAndCancel() }
            let denied = AliceAPIClient(mode: .remote(baseURL: url, authToken: access), session: deniedSession)
            do {
                _ = try await denied.listMemories(sessionId: "ios-fixture", avatarId: "alice", beforeId: nil)
                throw InteropFailure(code: "DISALLOWED_ORIGIN_ACCEPTED")
            } catch let error as AliceAPIError {
                switch error {
                case .httpStatus(403), .httpFailure(status: 403, code: _): break
                default: throw InteropFailure(code: "EXPECTED_403")
                }
            }
            print("AL16_HTTP_SWIFT_PASSED: real URLSession HTTP canonical Stub contract, cross-session Web seed, correction, 409, forget/retry, pagination, avatar isolation, 401 and CORS403. Await Web final verification; not iOS/UI/live-model acceptance.")
        } catch let error as InteropFailure {
            print("AL16_HTTP_FAILED: stage=\(stage) assertion=\(error.code)"); exit(1)
        } catch let error as URLError {
            print("AL16_HTTP_FAILED: stage=\(stage) transport=\(error.code.rawValue); no automatic retry."); exit(1)
        } catch let error as AliceAPIError {
            switch error {
            case .httpStatus(let status), .httpFailure(status: let status, code: _):
                print("AL16_HTTP_FAILED: stage=\(stage) status=\(status); no automatic retry.")
            default:
                print("AL16_HTTP_FAILED: stage=\(stage) client_validation; no automatic retry.")
            }
            exit(1)
        } catch {
            // Never print URL/token, raw response, content or upstream error text.
            print("AL16_HTTP_FAILED: stage=\(stage) request_or_decode; no automatic retry."); exit(1)
        }
    }
}
