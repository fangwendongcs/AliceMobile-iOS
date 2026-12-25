//
//  AliceMobileTests.swift
//  AliceMobileTests
//
//  Created by 方文栋 on 2026/6/6.
//

import Foundation
import Testing
@testable import AliceMobile

@MainActor
struct AliceMobileTests {

    @Test func personaMigrationIncludesExpectedCharacters() async throws {
        #expect(CompanionPersona.all.map(\.avatarId) == ["alice", "osa_shiro", "osa_wambo"])
        #expect(CompanionPersona.find(avatarId: "alice").personaId == "alice_default")
        #expect(CompanionPersona.find(avatarId: "osa_shiro").tone == "calm_gentle")
        #expect(CompanionPersona.find(avatarId: "osa_wambo").defaultMotion.positiveSlot == .chat)
    }

    @Test func motionSlotsMapToNativeAvatarStates() async throws {
        #expect(AvatarStateReducer.state(for: .headTap) == .headAction)
        #expect(AvatarStateReducer.state(for: .armTap) == .armAction)
        #expect(AvatarStateReducer.state(for: .legTap) == .legAction)
        #expect(AvatarStateReducer.state(for: .chat) == .reacting)
        #expect(AvatarStateReducer.state(for: .speaking) == .speaking)
    }

    @Test func riveAvatarStateMachineCodesStayStable() async throws {
        #expect(RiveAvatarAsset.fileName == "alice_avatar")
        #expect(RiveAvatarAsset.resourceName == "alice_avatar.riv")
        #expect(RiveAvatarAsset.expectedStateMachineName == "AliceAvatar")
        #expect(RiveAvatarInput.avatarState == "avatar_state")
        #expect(RiveAvatarInput.emotion == "emotion")
        #expect(RiveAvatarInput.tone == "tone")
        #expect(RiveAvatarInput.intensity == "intensity")
        #expect(RiveAvatarInput.isSpeaking == "is_speaking")
        #expect(RiveAvatarStateMachineBridge.code(for: AvatarState.idle) == 2)
        #expect(RiveAvatarStateMachineBridge.code(for: AvatarState.speaking) == 5)
        #expect(RiveAvatarStateMachineBridge.code(for: Emotion.happy) == 2)
        #expect(RiveAvatarStateMachineBridge.code(for: AffectTone.playful) == 1)
    }

    @Test func riveAssetStatusExplainsMissingAsset() async throws {
        let status = RiveAvatarAsset.status(in: Bundle(for: BundleProbe.self))

        #expect(status.isAvailable == false)
        #expect(status.label == "Using SwiftUI fallback")
        #expect(status.detail.contains("alice_avatar.riv"))
    }

    @Test func riveTapTriggersKeepBodyPartSemantics() async throws {
        #expect(RiveAvatarInput.tapTrigger(for: .head) == "tap_head")
        #expect(RiveAvatarInput.tapTrigger(for: .arm) == "tap_arm")
        #expect(RiveAvatarInput.tapTrigger(for: .leg) == "tap_leg")
        #expect(RiveAvatarInput.tapTrigger(for: .body) == "tap_body")
        #expect(RiveAvatarInput.tapTrigger(for: .chat) == "tap_chat")
    }

    @Test func mockDialogueKeepsIOSContractShape() async throws {
        let client = AliceAPIClient()
        let response = try await client.sendDialogue(
            DialogueRequest(
                message: "你好，测试状态",
                sessionId: "ios-test-session",
                avatarId: "alice",
                options: .mvpDefaults(avatarId: "alice", memoryEnabled: true)
            )
        )

        #expect(response.reply.contains("Alice"))
        #expect(response.companionState.isMock == true)
        #expect(response.avatarDirective.source == "mock_contract")
        #expect(response.meta.persona?.avatarId == "alice")
        #expect(response.memory.sessionId == "ios-test-session")
        #expect(response.memory.longTerm?.count == 0)
        #expect(response.affect.reason == "mock_contract")
        #expect(response.affect.motion.slot == .speaking)
    }

    @Test func remoteDialogueEnvelopeDecodesSuccessShape() async throws {
        let data = Data("""
        {
          "ok": true,
          "data": {
            "reply": "Remote dialogue is ready.",
            "affect": {
              "emotion": "warm",
              "intensity": 0.48,
              "tone": "gentle",
              "reason": "default_warm",
              "voice": { "style": "gentle", "rate": 1.02, "pitch": 1.1 },
              "motion": { "slot": "speaking", "intensity": 0.45 }
            },
            "meta": {
              "mode": "llm_stub",
              "orchestration": "agent_pipeline",
              "persona": {
                "avatarId": "alice",
                "personaId": "alice_default",
                "name": "Alice",
                "tone": "warm_playful",
                "voiceStyle": "gentle",
                "motionStyle": "light",
                "memoryStrategy": "session_scoped_conservative"
              },
              "provider": "stub",
              "model": "stub"
            }
          }
        }
        """.utf8)

        let response = try AliceAPIResponseDecoder.decodeDialogue(data: data)

        #expect(response.reply == "Remote dialogue is ready.")
        #expect(response.affect.motion.slot == .speaking)
        #expect(response.avatarDirective.state == .speaking)
        #expect(response.companionState.emotion == .warm)
        #expect(response.meta.persona?.avatarId == "alice")
    }

    @Test func webDialogueContractDecodesCompanionStateAndAvatarDirective() async throws {
        let data = Data("""
        {
          "ok": true,
          "data": {
            "reply_text": "Web contract reply.",
            "companion_state": {
              "status": "connected",
              "emotion": "curious",
              "tone": "calm",
              "avatar_state": "thinking",
              "memory_status": {
                "used": true,
                "status": "ready",
                "long_term_count": 2
              },
              "is_mock": false
            },
            "emotion": "happy",
            "tone": "playful",
            "avatar_directive": {
              "avatar_state": "reacting",
              "motion_slot": "happy",
              "intensity": 0.73,
              "duration_ms": 1200,
              "return_to": "idle",
              "source": "web_backend"
            },
            "memory": {
              "used": true,
              "status": "ready",
              "session_id": "ios-test-session",
              "avatar_id": "alice",
              "long_term": {
                "used": true,
                "status": "ready",
                "count": 2,
                "items": []
              }
            },
            "memory_status": {
              "used": true,
              "status": "ready",
              "long_term_count": 2
            },
            "tts_status": {
              "used": false,
              "status": "not_requested"
            }
          }
        }
        """.utf8)

        let response = try AliceAPIResponseDecoder.decodeDialogue(data: data)

        #expect(response.reply == "Web contract reply.")
        #expect(response.companionState.status == "connected")
        #expect(response.companionState.avatarState == .thinking)
        #expect(response.affect.emotion == .happy)
        #expect(response.affect.tone == .playful)
        #expect(response.avatarDirective.state == .reacting)
        #expect(response.avatarDirective.motionSlot == .happy)
        #expect(response.avatarDirective.source == "web_backend")
        #expect(response.memoryStatus.longTermCount == 2)
        #expect(response.ttsStatus.status == "not_requested")
    }

    @Test func sharedBackendCanonicalContractFixturesDecodeCleanly() async throws {
        guard let fixturePath = ProcessInfo.processInfo.environment["ALICE_CONTRACT_FIXTURE_PATH"],
              !fixturePath.isEmpty else {
            return
        }
        let raw = try Data(contentsOf: URL(fileURLWithPath: fixturePath))
        let rootObject = try #require(try JSONSerialization.jsonObject(with: raw) as? [String: Any])
        #expect(rootObject["schema"] as? String == "alice.canonical-contracts.v1")

        let dialogueData = try JSONSerialization.data(withJSONObject: try #require(rootObject["dialogueEnvelope"]))
        let dialogue = try AliceAPIResponseDecoder.decodeDialogue(data: dialogueData)
        #expect(dialogue.reply == "好的，我记下了你喜欢安静的雨声。")
        #expect(dialogue.companionState.isMock == false)
        #expect(dialogue.companionState.emotion == .warm)
        #expect(dialogue.avatarDirective.state == .speaking)
        #expect(dialogue.memory.sessionId == "session-canonical-fixture")
        #expect(dialogue.memory.longTerm?.count == 1)
        #expect(dialogue.meta.provider == "deepseek")
        #expect(dialogue.meta.model == "deepseek-flash")
        #expect(dialogue.ttsStatus.status == "pending")

        let decoder = JSONDecoder()
        let pageData = try JSONSerialization.data(withJSONObject: try #require(rootObject["memoryPageEnvelope"]))
        let pageEnvelope = try decoder.decode(APIEnvelope<MemoryManagementPage>.self, from: pageData)
        let page = try #require(pageEnvelope.data)
        #expect(pageEnvelope.ok == true)
        #expect(page.avatarId == "alice")
        #expect(page.longTerm.ownership?.scope == "profile")
        #expect(page.longTerm.ownership?.profileId == "local-user")
        #expect(page.longTerm.items.count == 1)
        #expect(page.longTerm.items[0].content == "我喜欢安静的雨声")

        let mutationData = try JSONSerialization.data(withJSONObject: try #require(rootObject["memoryMutationEnvelope"]))
        let mutationEnvelope = try decoder.decode(APIEnvelope<MemoryMutationResult>.self, from: mutationData)
        let mutation = try #require(mutationEnvelope.data)
        #expect(mutationEnvelope.ok == true)
        #expect(mutation.historyReset == true)
        #expect(mutation.item?.content == "喜欢安静的雨声与温热的清茶")
        #expect(mutation.item?.version != page.longTerm.items[0].version)
    }

    @Test func remoteDialogueEnvelopeDecodesBackendError() async throws {
        let data = Data("""
        {
          "ok": false,
          "error": {
            "code": "LLM_NOT_CONFIGURED",
            "message": "Backend provider is not configured."
          }
        }
        """.utf8)

        do {
            _ = try AliceAPIResponseDecoder.decodeDialogue(data: data)
            Issue.record("Expected backend error.")
        } catch let error as AliceAPIError {
            #expect(error == .backend(code: "LLM_NOT_CONFIGURED", message: "Backend provider is not configured."))
        }
    }

    @Test func appSettingsRejectsNonHTTPBackendURL() async throws {
        #expect(AppSettingsStore.normalizedURL(from: "http://127.0.0.1:3000") != nil)
        #expect(AppSettingsStore.normalizedURL(from: "https://example.com") != nil)
        #expect(AppSettingsStore.normalizedURL(from: "file:///tmp/backend") == nil)
        #expect(AppSettingsStore.normalizedURL(from: "not a url") == nil)
        #expect(AppSettingsStore.normalizedURL(from: "https://fixture.invalid?access=example") == nil)
        #expect(AppSettingsStore.normalizedURL(from: "http:///missing-host") == nil)
        #expect(AppSettingsStore.normalizedAPIMode(from: "remote") == .localhost)
        #expect(AppSettingsStore.effectiveBackendBaseURLString(mode: .mock, lanBaseURL: "") == nil)
        #expect(AppSettingsStore.effectiveBackendBaseURLString(mode: .localhost, lanBaseURL: "") == "http://127.0.0.1:3000")
        #expect(AppSettingsStore.effectiveBackendBaseURL(mode: .lan, lanBaseURL: "") == nil)
        #expect(AppSettingsStore.effectiveBackendBaseURL(mode: .lan, lanBaseURL: "http://macbook.local:3000") != nil)
    }

    @Test func voiceOutputEnabledDefaultsToOn() async throws {
        let settings = AppSettingsStore(defaults: isolatedDefaults())
        let voiceOutput = SuspendedVoiceOutput()
        let viewModel = ChatViewModel(settingsStore: settings, voiceOutput: voiceOutput)

        #expect(settings.voiceOutputEnabled == true)
        #expect(viewModel.voiceOutputEnabled == true)
        #expect(viewModel.ttsStatus == .notRequested)
    }

    @Test func replyTriggersLocalSpeakingStateWhenVoiceEnabled() async throws {
        let settings = AppSettingsStore(defaults: isolatedDefaults())
        settings.voiceOutputEnabled = true
        let response = voiceFixtureResponse(reply: "Alice 正在用本地语音回应。")
        let voiceOutput = SuspendedVoiceOutput()
        let viewModel = ChatViewModel(
            settingsStore: settings,
            apiClientFactory: { _, _, _ in FixtureAliceAPIClient(response: response) },
            voiceOutput: voiceOutput
        )

        viewModel.draft = "hello"
        viewModel.sendDraft()
        try await waitUntil { voiceOutput.spokenTexts == [response.reply] }

        #expect(viewModel.messages.last?.text == response.reply)
        #expect(viewModel.avatarState == .speaking)
        #expect(viewModel.companionState.avatarState == .speaking)
        #expect(viewModel.avatarDirective.source == "ios_avspeech")
        #expect(viewModel.ttsStatus.status == "speaking")

        voiceOutput.finish()
        try await waitUntil { viewModel.ttsStatus.status == "completed" && viewModel.avatarState == .idle }

        #expect(viewModel.avatarDirective.source == "ios_avspeech_return")
    }

    @Test func completedVoiceCannotReturnToSpeakingFromServerHint() async throws {
        let settings = AppSettingsStore(defaults: isolatedDefaults())
        settings.voiceOutputEnabled = true
        var reply = voiceFixtureResponse(reply: "合成结束状态测试")
        reply.avatarDirective.returnTo = .speaking
        let client = FixtureAliceAPIClient(response: reply)
        let voice = SuspendedVoiceOutput()
        let vm = ChatViewModel(settingsStore: settings, apiClientFactory: { _, _, _ in client }, voiceOutput: voice)
        defer { vm.setActive(false) }
        vm.draft = "合成消息"
        vm.sendDraft()
        try await waitUntil { vm.ttsStatus.status == "speaking" }
        voice.finish()
        try await waitUntil { vm.ttsStatus.status == "completed" }
        #expect(vm.avatarState == .idle)
        #expect(vm.companionState.avatarState == .idle)
        #expect(!vm.avatarRenderContext.isSpeaking)
    }

    @Test func voiceDisabledDoesNotTriggerLocalSpeakingState() async throws {
        let settings = AppSettingsStore(defaults: isolatedDefaults())
        settings.voiceOutputEnabled = false
        let response = voiceFixtureResponse(reply: "Voice disabled reply.")
        let voiceOutput = SuspendedVoiceOutput()
        let viewModel = ChatViewModel(
            settingsStore: settings,
            apiClientFactory: { _, _, _ in FixtureAliceAPIClient(response: response) },
            voiceOutput: voiceOutput
        )

        viewModel.draft = "hello"
        viewModel.sendDraft()
        try await waitUntil { viewModel.messages.last?.text == response.reply }

        #expect(voiceOutput.spokenTexts.isEmpty)
        #expect(viewModel.voiceOutputEnabled == false)
        #expect(viewModel.ttsStatus == .disabled)
        #expect(viewModel.avatarState != .speaking)
        #expect(viewModel.avatarDirective.source == "test_contract")
    }

    @Test func remoteDialogueFailureRemainsVisibleWithoutMockSuccess() async throws {
        let settings = AppSettingsStore(defaults: isolatedDefaults())
        settings.apiMode = .localhost
        settings.voiceOutputEnabled = false
        var requestedModes: [AppAPIMode] = []
        let viewModel = ChatViewModel(settingsStore: settings, apiClientFactory: { mode, _, _ in
            requestedModes.append(mode)
            return FailingAliceAPIClient()
        }, voiceOutput: SuspendedVoiceOutput())

        viewModel.draft = "hello"
        viewModel.sendDraft()
        try await waitUntil { !viewModel.isSending && viewModel.errorMessage != nil }

        #expect(requestedModes == [.localhost])
        #expect(viewModel.connectionStateLabel == "disconnected")
        #expect(viewModel.errorMessage?.contains("503") == true)
        #expect(viewModel.companionState.isMock == false)
        #expect(viewModel.contractStateLabel == "error")
        #expect(viewModel.messages.last?.role == .system)
        #expect(viewModel.avatarDirective.source == "api_error")
    }

    @Test func canonicalDialogueV1DecodesWithoutLegacyFields() throws {
        let response = try AliceAPIResponseDecoder.decodeDialogue(data: canonicalDialogueFixture)
        #expect(response.reply == "Canonical reply")
        #expect(response.affect.emotion == .warm)
        #expect(response.affect.intensity == 0.48)
        #expect(response.companionState.avatarState == .speaking)
        #expect(response.avatarDirective.state == .speaking)
        #expect(response.ttsStatus.status == "pending")
        #expect(response.memory.sessionId == "fixture-session")
    }

    @Test func malformedSuccessEnvelopeCannotBecomeEmptyReply() throws {
        for json in ["{\"ok\":true,\"data\":{}}", "{\"ok\":true,\"data\":{\"reply_text\":12}}", "{}"] {
            do {
                _ = try AliceAPIResponseDecoder.decodeDialogue(data: Data(json.utf8))
                Issue.record("Expected malformed response to fail")
            } catch {}
        }
    }

    @Test func remoteRequestDefaultDoesNotSelectStub() throws {
        let request = DialogueRequest(message: "hello", sessionId: "fixture-session", avatarId: "alice", options: .mvpDefaults(avatarId: "alice", memoryEnabled: true))
        #expect(request.provider != "stub")
        #expect(request.model != "stub")
    }

    @Test func canonicalFieldsTakePrecedenceAndPreserveSemanticMetadata() throws {
        var root = try #require(JSONSerialization.jsonObject(with: canonicalDialogueFixture) as? [String: Any])
        var data = try #require(root["data"] as? [String: Any])
        data["reply"] = "Old reply must not win"
        data["tts_status"] = ["used": true, "status": "old_status"]
        root["data"] = data
        let response = try AliceAPIResponseDecoder.decodeDialogue(data: JSONSerialization.data(withJSONObject: root))
        #expect(response.reply == "Canonical reply")
        #expect(response.avatarDirective.motionSlot == .speaking)
        #expect(response.avatarDirective.emotion == .warm)
        #expect(response.avatarDirective.gesture == "soft_nod")
        #expect(response.avatarDirective.gaze == "user")
        #expect(response.avatarDirective.lipSync == "auto")
        #expect(response.memoryEvent?.badge == "context")
        #expect(response.memory.longTerm == nil)
        #expect(response.tts?.status == "pending")
        #expect(response.tts?.audioURL == nil)
        #expect(response.ttsStatus.used == false)
        #expect(response.contract?.version == "dialogue.v1")
        #expect(response.contract?.rendererAgnostic == true)
    }

    @Test func backendStubFallbackRemainsVisibleWithNullModel() async throws {
        var root = try #require(JSONSerialization.jsonObject(with: canonicalDialogueFixture) as? [String: Any])
        var data = try #require(root["data"] as? [String: Any])
        data["meta"] = ["mode": "llm_fallback_stub", "provider": "custom", "model": NSNull(), "fallback": ["applied": true, "reason": "not_configured"]]
        root["data"] = data
        let response = try AliceAPIResponseDecoder.decodeDialogue(data: JSONSerialization.data(withJSONObject: root))
        #expect(response.meta.model.isEmpty)
        #expect(response.meta.fallback?.reason == "not_configured")
        #expect(response.companionState.isMock == true)
        let settings = AppSettingsStore(defaults: isolatedDefaults())
        settings.apiMode = .localhost
        settings.voiceOutputEnabled = false
        let viewModel = ChatViewModel(settingsStore: settings, apiClientFactory: { _, _, _ in
            FixtureAliceAPIClient(response: response)
        }, voiceOutput: SuspendedVoiceOutput())
        viewModel.draft = "hello"
        viewModel.sendDraft()
        try await waitUntil { !viewModel.isSending && viewModel.messages.last?.text == response.reply }
        #expect(viewModel.errorMessage?.contains("Stub") == true)
        #expect(viewModel.contractStateLabel == "backend fallback (stub)")
        #expect(viewModel.memoryBadgeLabel == "context")
    }

    @Test func transportUsesDialogueRouteAndAuthenticatesMemory() async throws {
        let baseURL = try #require(URL(string: "https://fixture.invalid"))
        let fixtureToken = "synthetic-session-access"
        var paths: [String] = []
        let client = AliceAPIClient(mode: .remote(baseURL: baseURL, authToken: fixtureToken), requestLoader: { request in
            let url = try #require(request.url)
            paths.append(url.path)
            let headerMatches = request.value(forHTTPHeaderField: "Authorization") == "Bearer " + fixtureToken
            #expect(headerMatches)
            let data: Data
            if url.path == "/api/dialogue" {
                #expect(request.httpMethod == "POST")
                let body = try #require(request.httpBody)
                let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
                #expect(json["provider"] as? String == "deepseek")
                #expect(json["model"] as? String == "")
                #expect(json["message"] as? String == "hello")
                #expect(json["token"] == nil)
                let options = try #require(json["options"] as? [String: Any])
                #expect(options["useRag"] as? Bool == false)
                #expect(options["useWorkflow"] as? Bool == false)
                data = canonicalDialogueFixture
            } else {
                #expect(url.path == "/api/memory")
                #expect(request.httpMethod == "GET")
                let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
                #expect(query?.contains(URLQueryItem(name: "sessionId", value: "fixture-session")) == true)
                #expect(query?.contains(URLQueryItem(name: "avatarId", value: "alice")) == true)
                data = Data("""
                {"ok":true,"data":{"sessionId":"fixture-session","avatarId":"alice","longTerm":{"used":false,"status":"ready","count":0,"items":[],"totalCount":0,"nextCursor":null,"ownership":{"profileId":"local-user","scope":"profile","migrationRequired":false}}}}
                """.utf8)
            }
            return (data, try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
        })
        let response = try await client.sendDialogue(DialogueRequest(message: "hello", sessionId: "fixture-session", avatarId: "alice", options: .mvpDefaults(avatarId: "alice", memoryEnabled: true)))
        #expect(response.reply == "Canonical reply")
        let memory = try await client.fetchMemory(sessionId: "fixture-session", avatarId: "alice")
        #expect(memory.longTerm?.count == 0)
        #expect(paths == ["/api/dialogue", "/api/memory"])
    }

    @Test func remoteHTTPFailuresPreserveStatusAndNeverTriggerMock() async throws {
        for status in [401, 403, 503] {
            let baseURL = try #require(URL(string: "https://fixture.invalid"))
            let code = status == 401 ? "API_AUTH_REQUIRED" : status == 403 ? "API_AUTH_INVALID" : "LLM_UNAVAILABLE"
            var requests = 0
            let client = AliceAPIClient(mode: .remote(baseURL: baseURL, authToken: nil), requestLoader: { request in
                requests += 1
                let data = try JSONSerialization.data(withJSONObject: ["ok": false, "error": ["code": code, "message": "Sensitive upstream detail must not be displayed"]])
                return (data, try #require(HTTPURLResponse(url: baseURL, statusCode: status, httpVersion: nil, headerFields: nil)))
            })
            do {
                _ = try await client.fetchMemory(sessionId: "fixture-session", avatarId: "alice")
                Issue.record("Expected memory authentication/service error")
            } catch let error as AliceAPIError {
                #expect(error == .httpFailure(status: status, code: code))
                #expect(!error.localizedDescription.contains("Sensitive upstream"))
            }
            let settings = AppSettingsStore(defaults: isolatedDefaults())
            settings.apiMode = .localhost
            settings.voiceOutputEnabled = false
            var modes: [AppAPIMode] = []
            let viewModel = ChatViewModel(settingsStore: settings, apiClientFactory: { mode, _, _ in
                modes.append(mode)
                return client
            }, voiceOutput: SuspendedVoiceOutput())
            viewModel.draft = "hello"
            viewModel.sendDraft()
            try await waitUntil { !viewModel.isSending && viewModel.errorMessage != nil }
            #expect(modes == [.localhost])
            #expect(requests == 2)
            #expect(viewModel.errorMessage?.contains(String(status)) == true)
            #expect(viewModel.messages.last?.role == .system)
            #expect(viewModel.companionState.isMock == false)
        }
    }

    @Test func memorySuccessWithoutDataFailsInsteadOfInventingEmptyMemory() async throws {
        let baseURL = try #require(URL(string: "https://fixture.invalid"))
        let client = AliceAPIClient(mode: .remote(baseURL: baseURL, authToken: nil), requestLoader: { _ in
            (Data("{\"ok\":true}".utf8), try #require(HTTPURLResponse(url: baseURL, statusCode: 200, httpVersion: nil, headerFields: nil)))
        })
        do {
            _ = try await client.fetchMemory(sessionId: "fixture-session", avatarId: "alice")
            Issue.record("Expected missing memory data")
        } catch let error as AliceAPIError {
            #expect(error == .missingData)
        }
    }

    @Test func accessTokenIsSessionOnlyAndClearedWhenBackendChanges() async throws {
        let defaults = isolatedDefaults()
        let settings = AppSettingsStore(defaults: defaults)
        settings.apiMode = .localhost
        settings.voiceOutputEnabled = false
        let fixtureToken = "synthetic-session-access"
        var factoryReceivedToken = false
        let viewModel = ChatViewModel(settingsStore: settings, apiClientFactory: { _, _, token in
            factoryReceivedToken = token == fixtureToken
            return FailingAliceAPIClient()
        }, voiceOutput: SuspendedVoiceOutput())
        let storedBefore = defaults.dictionaryRepresentation() as NSDictionary
        viewModel.backendAccessToken = fixtureToken
        #expect(storedBefore.isEqual(to: defaults.dictionaryRepresentation()))
        viewModel.draft = "hello"
        viewModel.sendDraft()
        try await waitUntil { !viewModel.isSending && viewModel.errorMessage != nil }
        #expect(factoryReceivedToken)
        let recreated = ChatViewModel(settingsStore: AppSettingsStore(defaults: defaults), voiceOutput: SuspendedVoiceOutput())
        #expect(recreated.backendAccessToken.isEmpty)
        viewModel.backendBaseURL = "http://fixture.invalid:3000"
        #expect(viewModel.backendAccessToken.isEmpty)
        viewModel.backendAccessToken = fixtureToken
        viewModel.apiMode = .mock
        #expect(viewModel.backendAccessToken.isEmpty)
    }

    @Test func malformedAccessTokenDoesNotReachTransport() async throws {
        let baseURL = try #require(URL(string: "https://fixture.invalid"))
        var requestCount = 0
        let client = AliceAPIClient(mode: .remote(baseURL: baseURL, authToken: "invalid\r\nheader"), requestLoader: { _ in
            requestCount += 1
            throw AliceAPIError.invalidResponse
        })
        do {
            _ = try await client.fetchMemory(sessionId: "fixture-session", avatarId: "alice")
            Issue.record("Expected invalid access credential")
        } catch let error as AliceAPIError {
            #expect(error == .invalidAccessToken)
        }
        #expect(requestCount == 0)
    }

    @Test func publicHealthCheckDoesNotSendAccessToken() async throws {
        let baseURL = try #require(URL(string: "https://fixture.invalid"))
        let client = AliceAPIClient(mode: .remote(baseURL: baseURL, authToken: "synthetic-session-access"), requestLoader: { request in
            #expect(request.url?.path == "/api/health")
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            return (Data(), try #require(HTTPURLResponse(url: baseURL, statusCode: 200, httpVersion: nil, headerFields: nil)))
        })
        #expect(try await client.health())
    }

    @Test func malformedMemoryDataCannotBecomeReady() async throws {
        let baseURL = try #require(URL(string: "https://fixture.invalid"))
        for json in ["{\"ok\":true,\"data\":{}}", "{\"ok\":true,\"data\":{\"sessionId\":\"fixture-session\"}}", "{\"ok\":true,\"data\":{\"longTerm\":{}}}"] {
            let client = AliceAPIClient(mode: .remote(baseURL: baseURL, authToken: nil), requestLoader: { _ in
                (Data(json.utf8), try #require(HTTPURLResponse(url: baseURL, statusCode: 200, httpVersion: nil, headerFields: nil)))
            })
            do {
                _ = try await client.fetchMemory(sessionId: "fixture-session", avatarId: "alice")
                Issue.record("Malformed memory must not become ready")
            } catch {}
        }
    }

    @Test func baseURLNeverPersistsOrDisplaysCredentialComponents() throws {
        let defaults = isolatedDefaults()
        let settings = AppSettingsStore(defaults: defaults)
        for value in ["https://fixture-user:fixture-password@fixture.invalid", "https://fixture.invalid?access=synthetic", "https://fixture.invalid#synthetic"] {
            settings.backendBaseURL = value
            #expect(settings.backendBaseURL.isEmpty)
            #expect(defaults.string(forKey: "alice.mobile.backendBaseURL") == nil)
            #expect(AppSettingsStore.effectiveBackendBaseURLString(mode: .lan, lanBaseURL: value) == nil)
        }
        defaults.set("https://fixture.invalid?access=synthetic", forKey: "alice.mobile.backendBaseURL")
        let restored = AppSettingsStore(defaults: defaults)
        #expect(restored.backendBaseURL.isEmpty)
        #expect(defaults.string(forKey: "alice.mobile.backendBaseURL") == nil)
        settings.backendBaseURL = "https://fixture.invalid"
        #expect(defaults.string(forKey: "alice.mobile.backendBaseURL") == "https://fixture.invalid")
    }

    @Test func transportDoesNotExposeServerErrorText() async throws {
        let baseURL = try #require(URL(string: "https://fixture.invalid"))
        let client = AliceAPIClient(mode: .remote(baseURL: baseURL, authToken: "synthetic-session-access"), requestLoader: { request in
            (Data("{\"ok\":false,\"error\":{\"code\":\"API_AUTH_INVALID\",\"message\":\"synthetic-session-access upstream detail\"}}".utf8), try #require(HTTPURLResponse(url: baseURL, statusCode: 200, httpVersion: nil, headerFields: nil)))
        })
        do {
            _ = try await client.sendDialogue(DialogueRequest(message: "hello", sessionId: "fixture-session", avatarId: "alice", options: .mvpDefaults(avatarId: "alice", memoryEnabled: true)))
            Issue.record("Expected server-declared failure")
        } catch let error as AliceAPIError {
            #expect(error == .backend(code: "API_AUTH_INVALID", message: "对话接口返回失败。"))
        }
        do {
            _ = try await client.fetchMemory(sessionId: "fixture-session", avatarId: "alice")
            Issue.record("Expected server-declared memory failure")
        } catch let error as AliceAPIError {
            #expect(error == .backend(code: "API_AUTH_INVALID", message: "记忆接口返回失败。"))
        }
    }

}

private final class BundleProbe: NSObject {}

private struct FailingAliceAPIClient: AliceAPIClienting {
    var modeLabel: String { "Failing" }

    func health() async throws -> Bool {
        throw AliceAPIError.httpStatus(503)
    }

    func sendDialogue(_ request: DialogueRequest) async throws -> DialogueResponse {
        throw AliceAPIError.httpStatus(503)
    }

    func fetchMemory(sessionId: String, avatarId: String) async throws -> MemoryState {
        throw AliceAPIError.httpStatus(503)
    }
}

private struct FixtureAliceAPIClient: AliceAPIClienting {
    var response: DialogueResponse
    var modeLabel: String { "Fixture" }

    func health() async throws -> Bool {
        true
    }

    func sendDialogue(_ request: DialogueRequest) async throws -> DialogueResponse {
        response
    }

    func fetchMemory(sessionId: String, avatarId: String) async throws -> MemoryState {
        response.memory
    }
}

@MainActor
private final class SuspendedVoiceOutput: VoiceOutputing {
    private(set) var spokenTexts: [String] = []
    private var continuation: CheckedContinuation<Void, Error>?

    func speak(_ text: String, voice: VoiceAffect, persona: CompanionPersona) async throws {
        spokenTexts.append(text)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            self.continuation = continuation
        }
    }

    func stop() {
        continuation?.resume(throwing: CancellationError())
        continuation = nil
    }

    func finish() {
        continuation?.resume()
        continuation = nil
    }
}

private func voiceFixtureResponse(reply: String) -> DialogueResponse {
    let memory = MemoryState.empty(sessionId: "voice-test-session", avatarId: "alice", used: true)
    let memoryStatus = MemoryStatus(memory: memory)
    let affect = Affect(
        emotion: .warm,
        intensity: 0.5,
        tone: .gentle,
        reason: "voice_test_contract",
        voice: .gentle,
        motion: MotionAffect(slot: .chat, intensity: 0.4)
    )

    return DialogueResponse(
        reply: reply,
        memory: memory,
        affect: affect,
        companionState: CompanionState(
            status: "mock",
            emotion: .warm,
            tone: .gentle,
            avatarState: .reacting,
            memoryStatus: memoryStatus,
            isMock: true
        ),
        avatarDirective: AvatarDirective(
            state: .reacting,
            motionSlot: .chat,
            intensity: 0.4,
            returnTo: .idle,
            source: "test_contract"
        ),
        memoryStatus: memoryStatus,
        ttsStatus: .notRequested
    )
}

private func isolatedDefaults() -> UserDefaults {
    let suiteName = "AliceMobileTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    return defaults
}

@MainActor
private func waitUntil(
    timeoutNanoseconds: UInt64 = 1_000_000_000,
    condition: @escaping () -> Bool
) async throws {
    let step: UInt64 = 25_000_000
    var elapsed: UInt64 = 0
    while elapsed < timeoutNanoseconds {
        if condition() {
            return
        }
        try await Task.sleep(nanoseconds: step)
        elapsed += step
    }
    Issue.record("Timed out waiting for async condition.")
}

private let canonicalDialogueFixture = Data("""
{
  "ok": true,
  "data": {
    "reply_text": "Canonical reply",
    "companion_state": "speaking",
    "emotion": {"name": "warm", "intensity": 0.48},
    "tone": "gentle",
    "avatar_directive": {"state": "speaking", "emotion": "warm", "gesture": "soft_nod", "gaze": "user", "lip_sync": "auto", "intensity": 0.48},
    "memory_event": {"short_context_updated": true, "long_term_memory_changed": false, "badge": "context", "status": "ready", "session_id": "fixture-session", "avatar_id": "alice"},
    "tts": {"status": "pending", "audio_url": null},
    "contract": {"version": "dialogue.v1", "renderer_agnostic": true, "consumer": "web_ios_shared_backend"}
  }
}
""".utf8)
