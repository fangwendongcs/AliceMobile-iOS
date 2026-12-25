import Foundation
import Testing
@testable import AliceMobile

@MainActor
struct MemoryManagementTests {
    @Test func legacyOwnershipEmptyLastPageAndEditedItemOutsidePageRemainCompatible() throws {
        let decoder = JSONDecoder()
        var item = memoryItemJSON(3)
        item["scope"] = "session"; item["profileId"] = NSNull()
        var list = memoryListJSON([3])
        list["items"] = [item]
        list["ownership"] = ["profileId": NSNull(), "scope": "session", "migrationRequired": true]
        let legacy = try decoder.decode(ManagedMemoryList.self, from: JSONSerialization.data(withJSONObject: list))
        #expect(legacy.ownership?.migrationRequired == true && legacy.items[0].profileId == nil)
        item["scope"] = "global"; list["items"] = [item]
        #expect(try decoder.decode(ManagedMemoryList.self, from: JSONSerialization.data(withJSONObject: list)).items[0].scope == "global")
        let last = try decoder.decode(ManagedMemoryList.self, from: JSONSerialization.data(withJSONObject: memoryListJSON([], total: 50)))
        #expect(last.items.isEmpty && last.totalCount == 50 && last.nextCursor == nil)
        let mutation: [String: Any] = ["item": memoryItemJSON(1), "historyReset": true,
                                     "longTerm": memoryListJSON([9, 8], total: 30, cursor: "8")]
        let result = try decoder.decode(MemoryMutationResult.self, from: JSONSerialization.data(withJSONObject: mutation))
        #expect(result.item?.id == 1 && result.longTerm.items.map(\.id) == [9, 8])
    }

    @Test func changingSessionInvalidatesManagementAndRebindsSummary() async throws {
        let f = MemoryChatFixture(); defer { f.dispose() }
        f.vm.openMemoryManagement(); try await memoryEventually { f.client.reads.count == 1 }
        let oldSession = f.vm.sessionId
        f.settings.sessionId = "synthetic-next-session"
        f.client.finishRead(0, ids: [3], session: oldSession)
        await memoryDrain()
        #expect(f.vm.memoryManagement.items.isEmpty && f.vm.memoryManagement.requiresRefresh)
        #expect(f.vm.memoryState.sessionId == "synthetic-next-session")
        f.vm.openMemoryManagement(); try await memoryEventually { f.client.reads.count == 2 }
        #expect(f.client.reads[1].session == "synthetic-next-session")
        f.client.finishRead(1, ids: [5], session: "synthetic-next-session")
        try await memoryEventually { f.vm.memoryManagement.canEdit }
        #expect(f.vm.memoryManagement.items.map(\.id) == [5])
    }

    @Test func canonicalListAndMutationWireRoundTrip() async throws {
        var requests: [URLRequest] = []
        let client = AliceAPIClient(mode: .remote(baseURL: URL(string: "https://memory.invalid")!, authToken: "synthetic-access"), requestLoader: { request in
            requests.append(request)
            let value: [String: Any]
            switch request.httpMethod {
            case "PATCH": value = ["item": memoryItemJSON(3), "historyReset": true, "longTerm": memoryListJSON([3])]
            case "DELETE": value = ["deleted": true, "unchanged": true, "historyReset": false, "longTerm": memoryListJSON([])]
            default: value = ["sessionId": "fixture", "avatarId": "alice", "longTerm": memoryListJSON([3, 2], total: 3, cursor: "2")]
            }
            return try memoryHTTP(request, value)
        })
        let page = try await client.listMemories(sessionId: "fixture", avatarId: "alice", beforeId: "9")
        #expect(page.longTerm.items.map(\.id) == [3, 2])
        #expect(page.longTerm.nextCursor == "2")
        #expect(URLComponents(url: requests[0].url!, resolvingAgainstBaseURL: false)?.queryItems?.contains(URLQueryItem(name: "beforeId", value: "9")) == true)
        let correction = try await client.mutateMemory(id: 3, sessionId: "fixture", avatarId: "alice", expectedVersion: memoryVersion, content: " 更正合成记忆 ")
        #expect(correction.historyReset)
        let deletion = try await client.mutateMemory(id: 3, sessionId: "fixture", avatarId: "alice", expectedVersion: memoryVersion, content: nil)
        #expect(deletion.unchanged == true && !deletion.historyReset)
        for request in requests {
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic-access")
            #expect(!request.url!.absoluteString.contains("synthetic-access"))
            #expect(request.timeoutInterval == 30)
        }
        let patch = try JSONSerialization.jsonObject(with: requests[1].httpBody!) as! [String: Any]
        #expect(patch["expectedVersion"] as? String == memoryVersion)
        #expect(patch["content"] as? String == "更正合成记忆")
        let delete = try JSONSerialization.jsonObject(with: requests[2].httpBody!) as! [String: Any]
        #expect(delete["content"] == nil)
    }

    @Test func malformedOrForeignSuccessAndErrorMessagesNeverBecomeReady() async throws {
        let invalid: [[String: Any]] = [[:], ["sessionId": "fixture", "avatarId": "alice"],
            ["sessionId": "wrong-session", "avatarId": "alice", "longTerm": memoryListJSON([])],
            ["sessionId": "fixture", "avatarId": "shiro", "longTerm": memoryListJSON([])],
            ["sessionId": "fixture", "avatarId": "alice", "longTerm": memoryListJSON([2, 2])],
            ["sessionId": "fixture", "avatarId": "alice", "longTerm": memoryListJSON([2, 3])],
            ["sessionId": "fixture", "avatarId": "alice", "longTerm": memoryListJSON([3], total: 2, cursor: "9")]]
        for payload in invalid {
            let client = AliceAPIClient(mode: .remote(baseURL: URL(string: "https://memory.invalid")!, authToken: nil), requestLoader: { try memoryHTTP($0, payload) })
            await #expect(throws: (any Error).self) { try await client.listMemories(sessionId: "fixture", avatarId: "alice", beforeId: nil) }
        }
        for status in [401, 403, 409, 503] {
            let client = AliceAPIClient(mode: .remote(baseURL: URL(string: "https://memory.invalid")!, authToken: nil), requestLoader: { request in
                (Data("{\"ok\":false,\"error\":{\"message\":\"synthetic-private-error\",\"code\":\"MEMORY_VERSION_CONFLICT\"}}".utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
            })
            do { _ = try await client.listMemories(sessionId: "fixture", avatarId: "alice", beforeId: nil); Issue.record("Expected failure") }
            catch { #expect(!error.localizedDescription.contains("synthetic-private-error")) }
        }
    }

    @Test func invalidArgumentsAndMockNeverIssueManagementRequests() async throws {
        var calls = 0
        let client = AliceAPIClient(mode: .remote(baseURL: URL(string: "https://memory.invalid")!, authToken: nil), requestLoader: { request in calls += 1; return try memoryHTTP(request, [:]) })
        for cursor in ["0", "-1", "01", "9007199254740992", "not-id"] {
            await #expect(throws: AliceAPIError.invalidMemoryInput) { try await client.listMemories(sessionId: "fixture", avatarId: "alice", beforeId: cursor) }
        }
        for content in ["", " ", String(repeating: "🙂", count: 121)] {
            await #expect(throws: AliceAPIError.invalidMemoryInput) { try await client.mutateMemory(id: 1, sessionId: "fixture", avatarId: "alice", expectedVersion: memoryVersion, content: content) }
        }
        await #expect(throws: AliceAPIError.invalidMemoryInput) { try await client.mutateMemory(id: 0, sessionId: "fixture", avatarId: "alice", expectedVersion: "invalid", content: nil) }
        let mock = AliceAPIClient(mode: .mock)
        await #expect(throws: AliceAPIError.memoryManagementUnavailable) { try await mock.listMemories(sessionId: "fixture", avatarId: "alice", beforeId: nil) }
        #expect(calls == 0)
    }

    @Test func paginationRefreshAndWriteLockUseBackendCursorAndVersion() async throws {
        let f = MemoryFixture(); defer { f.dispose() }
        f.open(); try await memoryEventually { f.client.reads.count == 1 }
        f.client.finishRead(0, ids: [5, 4], total: 4, cursor: "4")
        try await memoryEventually { f.manager.canLoadMore }
        f.manager.loadMore(); f.manager.loadMore()
        try await memoryEventually { f.client.reads.count == 2 }
        #expect(f.client.reads[1].cursor == "4")
        f.client.finishRead(1, ids: [3, 2], total: 4)
        try await memoryEventually { !f.manager.isLoading }
        #expect(f.manager.items.map(\.id) == [5, 4, 3, 2])
        f.manager.beginEdit(f.manager.items[2]); f.manager.draft = "新的合成记忆"; f.manager.saveEdit()
        #expect(f.manager.isMutating && !f.manager.canEdit && !f.manager.canRefresh)
        f.manager.forget(f.manager.items[0]); f.manager.refresh()
        try await memoryEventually { f.client.writes.count == 1 }
        #expect(f.client.writes[0].id == 3 && f.client.writes[0].version == memoryVersion)
        #expect(f.client.reads.count == 2)
        f.client.finishWrite(0, result: memoryMutation(ids: [5, 4, 3, 2], editedID: 3))
        try await memoryEventually { !f.manager.isMutating }
        #expect(f.manager.editingID == nil && f.manager.draft.isEmpty && f.mutations == 1)
    }

    @Test func conflictAndUnknownWriteRequireRefreshAndRetainDraftWithoutRetry() async throws {
        // 原条目仍在当前页时：刷新后保留 editingID 与草稿。
        for error in [AliceAPIError.httpStatus(409), AliceAPIError.httpStatus(503)] {
            let f = MemoryFixture(); defer { f.dispose() }
            try await f.ready()
            f.manager.beginEdit(f.manager.items[0]); f.manager.draft = "未覆盖的草稿"; f.manager.saveEdit()
            try await memoryEventually { f.client.writes.count == 1 }
            f.client.writePending.removeValue(forKey: 0)?.resume(throwing: error)
            try await memoryEventually { !f.manager.isMutating }
            #expect(f.manager.requiresRefresh && !f.manager.canEdit)
            #expect(f.manager.draft == "未覆盖的草稿" && f.mutations == 0)
            f.manager.saveEdit(); f.manager.forget(f.manager.items[0]); await memoryDrain()
            #expect(f.client.writes.count == 1)
            f.manager.refresh(); try await memoryEventually { f.client.reads.count == 2 }
            f.client.finishRead(1, ids: [3])
            try await memoryEventually { f.manager.canEdit }
            #expect(f.manager.editingID == 3 && f.manager.draft == "未覆盖的草稿" && f.manager.draftWarning == nil)
        }
        // 原条目已不在当前页时：草稿转入 draftWarning 暂存，不静默丢失。
        let f = MemoryFixture(); defer { f.dispose() }
        try await f.ready()
        f.manager.beginEdit(f.manager.items[0]); f.manager.draft = "已删除条目的草稿"; f.manager.saveEdit()
        try await memoryEventually { f.client.writes.count == 1 }
        f.client.writePending.removeValue(forKey: 0)?.resume(throwing: AliceAPIError.httpStatus(409))
        try await memoryEventually { !f.manager.isMutating }
        f.manager.refresh(); try await memoryEventually { f.client.reads.count == 2 }
        f.client.finishRead(1, ids: [9])
        try await memoryEventually { f.manager.canEdit }
        #expect(f.manager.editingID == nil && f.manager.draftWarning == "已删除条目的草稿" && f.manager.items.map(\.id) == [9])
        f.manager.clearDraftWarning()
        #expect(f.manager.draftWarning == nil && f.manager.draft.isEmpty)
    }

    @Test func foregroundRestoreInvalidURLAndNonMemoryInteractionsBehaveSafely() async throws {
        // 退后台再回前台时，仅恢复刷新按钮可用性，不自动发起读取。
        let f = MemoryChatFixture(); defer { f.dispose() }
        f.vm.setActive(true)
        f.vm.openMemoryManagement(); try await memoryEventually { f.client.reads.count == 1 }
        f.client.finishRead(0, ids: [3], session: f.vm.sessionId)
        try await memoryEventually { f.vm.memoryManagement.canEdit }
        f.vm.triggerBodyPart(.head)
        f.vm.backendProvider = .openai
        #expect(f.vm.memoryManagement.canEdit && f.vm.memoryManagement.items.map(\.id) == [3])
        f.vm.setActive(false)
        #expect(!f.vm.memoryManagement.canRefresh)
        f.vm.setActive(true)
        #expect(f.vm.memoryManagement.canRefresh && f.client.reads.count == 1)

        // LAN 地址缺失或非法时，应明确报连接错误，而非误报 Mock 模式。
        let suite = "AL16-BAD-URL-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettingsStore(defaults: defaults)
        settings.apiMode = .lan; settings.backendBaseURL = ""
        let badVM = ChatViewModel(settingsStore: settings, voiceOutput: SilentMemoryVoice())
        badVM.setActive(true)
        badVM.openMemoryManagement()
        #expect(badVM.memoryManagement.statusText.contains("后端地址无效"))
    }

    @Test func rt02RefreshCountUncertainForegroundAndContractReset() async throws {
        let f = MemoryFixture(); defer { f.dispose() }
        f.open(); try await memoryEventually { f.client.reads.count == 1 }
        f.client.finishRead(0, ids: [5], total: 2, cursor: "5")
        try await memoryEventually { f.manager.canLoadMore }
        #expect(f.manager.statusText.contains("已读取 1 条，共 2 条"))
        f.manager.loadMore(); try await memoryEventually { f.client.reads.count == 2 }
        f.client.finishRead(1, ids: [4], total: 2)
        try await memoryEventually { f.manager.canEdit }
        #expect(f.manager.statusText.contains("已读取 2 条，共 2 条"))

        f.manager.forget(f.manager.items[0]); try await memoryEventually { f.client.writes.count == 1 }
        f.manager.invalidate()
        #expect(f.manager.statusText.contains("尚未确认"))
        f.manager.restoreClient(f.client, sessionID: "fixture", avatarID: "alice") { _ in }
        #expect(f.manager.statusText.contains("尚未确认") && f.manager.canRefresh)

        let suite = "RT02-CONTRACT-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettingsStore(defaults: defaults)
        settings.apiMode = .mock
        let vm = ChatViewModel(settingsStore: settings, voiceOutput: SilentMemoryVoice())
        vm.apiMode = .localhost
        #expect(vm.contractStateLabel != "backend fallback (stub)")

        let encoded = try JSONEncoder().encode(DialogueRequest(
            message: "hi",
            sessionId: "fixture",
            avatarId: "alice",
            turnId: "abc-123",
            options: .mvpDefaults(avatarId: "alice", memoryEnabled: true)
        ))
        let object = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(object["turnId"] as? String == "abc-123")
    }

    @Test func readFailureUnavailableAndCursorDriftBlockEditing() async throws {
        let f = MemoryFixture(); defer { f.dispose() }
        try await f.ready()
        f.manager.refresh(); try await memoryEventually { f.client.reads.count == 2 }
        f.client.readPending.removeValue(forKey: 1)?.resume(throwing: AliceAPIError.httpStatus(401))
        try await memoryEventually { !f.manager.isLoading }
        #expect(f.manager.requiresRefresh && f.manager.items.count == 1 && !f.manager.canEdit)
        f.manager.refresh(); try await memoryEventually { f.client.reads.count == 3 }
        f.client.readPending.removeValue(forKey: 2)?.resume(returning: MemoryManagementPage(sessionId: "fixture", avatarId: "alice", longTerm: ManagedMemoryList(used: false, status: "unavailable", count: 0, items: [], totalCount: nil, nextCursor: nil, ownership: nil)))
        try await memoryEventually { !f.manager.isLoading }
        #expect(!f.manager.isAvailable && f.manager.requiresRefresh)
        f.manager.refresh(); try await memoryEventually { f.client.reads.count == 4 }
        f.client.finishRead(3, ids: [9], total: 2, cursor: "9")
        try await memoryEventually { f.manager.canLoadMore }
        f.manager.loadMore(); try await memoryEventually { f.client.reads.count == 5 }
        f.client.finishRead(4, ids: [10], total: 2)
        try await memoryEventually { !f.manager.isLoading }
        #expect(f.manager.requiresRefresh && f.manager.items.map(\.id) == [9])
    }

    @Test func closingAndReopeningDropsLateReadAndWriteEvenWithIgnoringTransport() async throws {
        let f = MemoryFixture(); defer { f.dispose() }
        f.open(); try await memoryEventually { f.client.reads.count == 1 }
        f.manager.invalidate(); f.open(avatar: "shiro")
        try await memoryEventually { f.client.reads.count == 2 }
        f.client.finishRead(0, ids: [3]); f.client.finishRead(1, ids: [8], avatar: "shiro")
        try await memoryEventually { f.manager.canEdit }
        #expect(f.manager.items.map(\.id) == [8])
        f.manager.forget(f.manager.items[0]); try await memoryEventually { f.client.writes.count == 1 }
        f.manager.invalidate(); #expect(f.manager.statusText.contains("尚未确认"))
        f.open(); try await memoryEventually { f.client.reads.count == 3 }
        f.client.finishRead(2, ids: [7])
        f.client.finishWrite(0, result: memoryMutation(ids: [], deleted: true))
        try await memoryEventually { f.manager.canEdit }
        #expect(f.manager.items.map(\.id) == [7] && f.mutations == 0 && f.client.writes.count == 1)
    }

    @Test func forgettingOrChangingSessionInvalidatesReplayWithoutDeletingChat() async throws {
        for changeSession in [false, true] {
            let f = MemoryChatFixture()
            defer { f.dispose() }
            let vm = f.vm
            vm.draft = "synthetic original"
            vm.sendDraft()
            try await memoryEventually { f.client.dialogues.count == 1 }
            f.client.finishDialogue(0, reply: "original reply")
            try await memoryEventually { vm.canRegenerateReply }
            if changeSession {
                f.settings.sessionId = "next-session"
            } else {
                vm.openMemoryManagement()
                try await memoryEventually { f.client.reads.count == 1 }
                f.client.finishRead(0, ids: [3], session: vm.sessionId)
                try await memoryEventually { vm.memoryManagement.canEdit }
                vm.memoryManagement.forget(vm.memoryManagement.items[0])
                try await memoryEventually { f.client.writes.count == 1 }
                f.client.finishWrite(0, result: memoryMutation(ids: [], deleted: true))
                try await memoryEventually { !vm.memoryManagement.isMutating }
            }
            #expect(!vm.canRegenerateReply)
            vm.regenerateLastReply()
            await memoryDrain()
            #expect(f.client.dialogues.count == 1)
            #expect(vm.messages.last?.text == "original reply")
        }
    }

    @Test func changingMemoryScopeDropsPreviousSummary() async throws {
        let changes: [(ChatViewModel) -> Void] = [
            { $0.apiMode = .mock }, { $0.backendBaseURL = "http://fixture.invalid" },
            { $0.backendAccessToken = "synthetic-next" }, { $0.memoryEnabled = false; $0.memoryEnabled = true }
        ]
        for change in changes {
            let f = MemoryChatFixture()
            defer { f.dispose() }
            let vm = f.vm
            vm.memoryEnabled = true
            vm.openMemoryManagement()
            try await memoryEventually { f.client.reads.count == 1 }
            f.client.finishRead(0, ids: [3, 4], session: vm.sessionId)
            try await memoryEventually { vm.memoryManagement.canEdit }
            vm.memoryManagement.forget(vm.memoryManagement.items[0])
            try await memoryEventually { f.client.writes.count == 1 }
            f.client.finishWrite(0, result: memoryMutation(ids: [4], deleted: true))
            try await memoryEventually { vm.memoryState.longTerm?.count == 1 }
            change(vm)
            #expect(vm.memoryState.longTerm?.count == 0)
            #expect(vm.companionState.memoryStatus?.longTermCount == 0)
        }
    }

    @Test func chatMutationLockAndConfirmedHistoryResetCancelOnlyCurrentDialogue() async throws {
        let f = MemoryChatFixture(); defer { f.dispose() }
        let vm = f.vm
        #expect(!vm.memoryEnabled)
        vm.openMemoryManagement(); try await memoryEventually { f.client.reads.count == 1 }
        f.client.finishRead(0, ids: [3], session: vm.sessionId)
        try await memoryEventually { vm.memoryManagement.canEdit }
        vm.draft = "pending dialogue"; vm.sendDraft()
        try await memoryEventually { f.client.dialogues.count == 1 }
        vm.memoryManagement.forget(vm.memoryManagement.items[0]); #expect(vm.memoryManagement.isMutating)
        vm.draft = "blocked draft"; #expect(!vm.canSendDraft && !vm.canRegenerateReply); vm.sendDraft()
        #expect(vm.draft == "blocked draft")
        try await memoryEventually { f.client.writes.count == 1 }
        f.client.finishWrite(0, result: memoryMutation(ids: [], deleted: true))
        try await memoryEventually { !vm.isSending }
        f.client.finishDialogue(0, reply: "late old reply")
        await memoryDrain()
        #expect(!vm.messages.contains { $0.text == "late old reply" })
        #expect(vm.messages.contains { $0.text == "pending dialogue" })
        #expect(vm.memoryState.turnCount == 0 && vm.canSendDraft)
    }

    @Test func unchangedDeleteDoesNotCancelCurrentDialogue() async throws {
        let f = MemoryChatFixture(); defer { f.dispose() }
        f.vm.openMemoryManagement(); try await memoryEventually { f.client.reads.count == 1 }
        f.client.finishRead(0, ids: [3], session: f.vm.sessionId)
        try await memoryEventually { f.vm.memoryManagement.canEdit }
        f.vm.draft = "current"; f.vm.sendDraft(); try await memoryEventually { f.client.dialogues.count == 1 }
        f.vm.memoryManagement.forget(f.vm.memoryManagement.items[0]); try await memoryEventually { f.client.writes.count == 1 }
        f.client.finishWrite(0, result: memoryMutation(ids: [], deleted: true, unchanged: true))
        try await memoryEventually { !f.vm.memoryManagement.isMutating }
        #expect(f.vm.isSending)
        f.client.finishDialogue(0, reply: "current reply"); try await memoryEventually { !f.vm.isSending }
        #expect(f.vm.messages.last?.text == "current reply")
    }

    @Test func chatContextChangesInvalidateMemoryReadsAndPendingMutationCallbacks() async throws {
        let changes: [(ChatViewModel) -> Void] = [{ $0.selectPersona(CompanionPersona.all[1]) }, { $0.backendAccessToken = "synthetic-next" },
            { $0.backendBaseURL = "http://fixture.invalid" }, { $0.memoryEnabled = true }, { $0.setActive(false) }, { $0.closeMemoryManagement() }]
        for change in changes {
            let f = MemoryChatFixture(); defer { f.dispose() }
            f.vm.openMemoryManagement(); try await memoryEventually { f.client.reads.count == 1 }
            f.client.finishRead(0, ids: [3], session: f.vm.sessionId); try await memoryEventually { f.vm.memoryManagement.canEdit }
            f.vm.memoryManagement.forget(f.vm.memoryManagement.items[0]); try await memoryEventually { f.client.writes.count == 1 }
            change(f.vm)
            let before = f.vm.memoryState
            f.client.finishWrite(0, result: memoryMutation(ids: [5], deleted: true))
            await memoryDrain()
            #expect(f.vm.memoryManagement.items.isEmpty && f.vm.memoryManagement.requiresRefresh)
            #expect(f.vm.memoryState == before)
        }
    }
}

private let memoryVersion = "v1-" + String(repeating: "a", count: 64)
private func memoryItemJSON(_ id: Int, avatar: String = "alice") -> [String: Any] {
    ["id": id, "type": "fact", "scope": "profile", "avatarId": avatar, "profileId": "local-user", "sessionId": "fixture", "content": "合成记忆\(id)", "status": "active", "version": memoryVersion]
}
private func memoryListJSON(_ ids: [Int], total: Int? = nil, cursor: String? = nil) -> [String: Any] {
    ["used": !ids.isEmpty, "status": "ready", "count": ids.count, "items": ids.map { memoryItemJSON($0) }, "totalCount": total ?? ids.count,
     "nextCursor": cursor as Any? ?? NSNull(), "ownership": ["profileId": "local-user", "scope": "profile", "migrationRequired": false]]
}
private func memoryHTTP(_ request: URLRequest, _ data: [String: Any]) throws -> (Data, URLResponse) {
    (try JSONSerialization.data(withJSONObject: ["ok": true, "data": data]), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
}
@MainActor private func memoryList(_ ids: [Int], total: Int? = nil, cursor: String? = nil, avatar: String = "alice") -> ManagedMemoryList {
    ManagedMemoryList(used: !ids.isEmpty, status: "ready", count: ids.count, items: ids.map { ManagedMemoryItem(id: $0, type: "fact", scope: "profile", avatarId: avatar, sessionId: "fixture", profileId: "local-user", content: "合成记忆\($0)", status: "active", version: memoryVersion) }, totalCount: total ?? ids.count, nextCursor: cursor, ownership: MemoryOwnership(profileId: "local-user", scope: "profile", migrationRequired: false))
}
@MainActor private func memoryMutation(ids: [Int], editedID: Int? = nil, deleted: Bool? = nil, unchanged: Bool? = nil) -> MemoryMutationResult {
    MemoryMutationResult(item: editedID.map { memoryList([$0]).items[0] }, deleted: deleted, unchanged: unchanged, historyReset: unchanged != true, longTerm: memoryList(ids))
}
@MainActor private final class MemoryFixture {
    let manager = MemoryManagementViewModel(), client = HeldMemoryClient()
    var mutations = 0
    func open(avatar: String = "alice") { manager.open(client: client, sessionID: "fixture", avatarID: avatar) { [weak self] _ in self?.mutations += 1 } }
    func ready() async throws { open(); try await memoryEventually { client.reads.count == 1 }; client.finishRead(0, ids: [3]); try await memoryEventually { manager.canEdit } }
    func dispose() { manager.invalidate(); client.releaseAll() }
}
@MainActor private final class MemoryChatFixture {
    let suite = "AL16-" + UUID().uuidString
    let defaults: UserDefaults
    let settings: AppSettingsStore
    let client = HeldMemoryClient()
    let vm: ChatViewModel
    init() {
        defaults = UserDefaults(suiteName: suite)!
        settings = AppSettingsStore(defaults: defaults)
        settings.apiMode = .localhost; settings.memoryEnabled = false; settings.voiceOutputEnabled = false
        let ownedClient = client
        vm = ChatViewModel(settingsStore: settings, apiClientFactory: { _, _, _ in ownedClient }, voiceOutput: SilentMemoryVoice())
    }
    func dispose() { vm.setActive(false); client.releaseAll(); defaults.removePersistentDomain(forName: suite) }
}
@MainActor private final class SilentMemoryVoice: VoiceOutputing {
    func speak(_ text: String, voice: VoiceAffect, persona: CompanionPersona) async throws {}
    func stop() {}
}
@MainActor private final class HeldMemoryClient: AliceAPIClienting, AliceMemoryClienting {
    var modeLabel = "memory fixture"
    struct Read { let session: String, avatar: String, cursor: String? }
    struct Write { let id: Int, version: String, content: String? }
    var reads: [Read] = [], writes: [Write] = [], dialogues: [DialogueRequest] = []
    var readPending: [Int: CheckedContinuation<MemoryManagementPage, Error>] = [:]
    var writePending: [Int: CheckedContinuation<MemoryMutationResult, Error>] = [:]
    var dialoguePending: [Int: CheckedContinuation<DialogueResponse, Error>] = [:]
    func health() async throws -> Bool { true }
    func fetchMemory(sessionId: String, avatarId: String) async throws -> MemoryState { .empty(sessionId: sessionId, avatarId: avatarId, used: false) }
    func listMemories(sessionId: String, avatarId: String, beforeId: String?) async throws -> MemoryManagementPage {
        let index = reads.count; reads.append(Read(session: sessionId, avatar: avatarId, cursor: beforeId))
        return try await withCheckedThrowingContinuation { readPending[index] = $0 }
    }
    func mutateMemory(id: Int, sessionId: String, avatarId: String, expectedVersion: String, content: String?) async throws -> MemoryMutationResult {
        let index = writes.count; writes.append(Write(id: id, version: expectedVersion, content: content))
        return try await withCheckedThrowingContinuation { writePending[index] = $0 }
    }
    func sendDialogue(_ request: DialogueRequest) async throws -> DialogueResponse {
        let index = dialogues.count; dialogues.append(request)
        return try await withCheckedThrowingContinuation { dialoguePending[index] = $0 }
    }
    func finishRead(_ index: Int, ids: [Int], total: Int? = nil, cursor: String? = nil, session: String = "fixture", avatar: String = "alice") {
        readPending.removeValue(forKey: index)?.resume(returning: MemoryManagementPage(sessionId: session, avatarId: avatar, longTerm: memoryList(ids, total: total, cursor: cursor, avatar: avatar)))
    }
    func finishWrite(_ index: Int, result: MemoryMutationResult) { writePending.removeValue(forKey: index)?.resume(returning: result) }
    func finishDialogue(_ index: Int, reply: String) {
        let data = try! JSONSerialization.data(withJSONObject: ["reply_text": reply, "meta": ["mode": "llm_only"]])
        dialoguePending.removeValue(forKey: index)?.resume(returning: try! JSONDecoder().decode(DialogueResponse.self, from: data))
    }
    func releaseAll() {
        for index in Array(readPending.keys) { readPending.removeValue(forKey: index)?.resume(throwing: CancellationError()) }
        for index in Array(writePending.keys) { writePending.removeValue(forKey: index)?.resume(throwing: CancellationError()) }
        for index in Array(dialoguePending.keys) { dialoguePending.removeValue(forKey: index)?.resume(throwing: CancellationError()) }
    }
}
@MainActor private func memoryEventually(_ condition: () -> Bool) async throws {
    for _ in 0..<100 { if condition() { return }; try await Task.sleep(nanoseconds: 10_000_000) }
    throw NSError(domain: "MemoryFixtureTimeout", code: 1)
}
@MainActor private func memoryDrain() async { for _ in 0..<20 { await Task.yield() } }
