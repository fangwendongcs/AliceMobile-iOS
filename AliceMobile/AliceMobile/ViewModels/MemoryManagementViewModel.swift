import Combine
import Foundation

@MainActor
final class MemoryManagementViewModel: ObservableObject {
    @Published private(set) var items: [ManagedMemoryItem] = []
    @Published private(set) var totalCount = 0
    @Published private(set) var nextCursor: String?
    @Published private(set) var ownership: MemoryOwnership?
    @Published private(set) var statusText = "打开后读取当前角色的记忆。"
    @Published private(set) var isLoading = false
    @Published private(set) var isMutating = false
    @Published private(set) var requiresRefresh = true
    @Published private(set) var isAvailable = false
    @Published private(set) var editingID: Int?
    @Published var draft = ""
    @Published private(set) var draftWarning: String?

    private var client: AliceMemoryClienting?
    private var sessionID = "", avatarID = ""
    private var revision = UUID()
    private var task: Task<Void, Never>?
    private var onMutation: ((MemoryMutationResult) -> Void)?
    private var retainDraftOnRefresh = false
    private var uncertainMutation = false

    var canEdit: Bool { isAvailable && !requiresRefresh && !isLoading && !isMutating }
    var canRefresh: Bool { client != nil && !isLoading && !isMutating }
    var canLoadMore: Bool { canEdit && nextCursor != nil }
    var sharingDescription: String {
        if ownership?.migrationRequired == true || ownership?.scope == "session" {
            return "当前后端仍使用旧会话归属，跨会话共享尚未启用；迁移需在后端单独处理。"
        }
        return "同一后端、同一角色的长期记忆可由 Web 与 iOS 共享；其他角色独立。"
    }

    func open(client: AliceMemoryClienting?, sessionID: String, avatarID: String,
              onMutation: @escaping (MemoryMutationResult) -> Void) {
        invalidate()
        uncertainMutation = false
        self.client = client
        self.sessionID = sessionID
        self.avatarID = avatarID
        self.onMutation = onMutation
        guard client != nil else {
            statusText = "请连接后端管理真实记忆；Mock 模式不提供记忆管理。"
            return
        }
        refresh()
    }

    /// 供连接地址校验失败时直接展示明确错误，避免被误报为 Mock 模式。
    func showConnectionError(_ message: String) {
        invalidate()
        statusText = message
    }

    /// 返回前台后仅恢复客户端引用与刷新按钮可用性，不自动重发读写请求。
    func restoreClient(_ client: AliceMemoryClienting?, sessionID: String, avatarID: String,
                       onMutation: @escaping (MemoryMutationResult) -> Void) {
        guard let client else {
            statusText = "请连接后端管理真实记忆；Mock 模式不提供记忆管理。"
            return
        }
        self.client = client
        self.sessionID = sessionID
        self.avatarID = avatarID
        self.onMutation = onMutation
        statusText = uncertainMutation
            ? "上次写入结果尚未确认。返回前台后请先点击「刷新记忆」核对，不会自动重试写入。"
            : "已返回前台，请点击「刷新记忆」重新读取。"
    }

    func clearDraftWarning() {
        draftWarning = nil
        if editingID == nil { draft = "" }
    }

    func invalidate() {
        let uncertain = isMutating || uncertainMutation
        uncertainMutation = uncertain
        revision = UUID()
        task?.cancel()
        task = nil
        client = nil
        onMutation = nil
        isLoading = false
        isMutating = false
        requiresRefresh = true
        isAvailable = false
        items = []
        totalCount = 0
        nextCursor = nil
        ownership = nil
        editingID = nil
        draft = ""
        draftWarning = nil
        retainDraftOnRefresh = false
        statusText = uncertain
            ? "上次写入结果尚未确认。重新打开后先读取后端，不会自动重试写入。"
            : "连接或角色已变化，请重新打开并刷新记忆。"
    }

    func refresh() { load(beforeID: nil) }
    func loadMore() {
        guard canLoadMore, let nextCursor else { return }
        load(beforeID: nextCursor)
    }

    private func load(beforeID: String?) {
        guard canRefresh, let client else { return }
        let current = revision, session = sessionID, avatar = avatarID
        isLoading = true
        statusText = "正在读取记忆…"
        task = Task { [weak self] in
            do {
                let page = try await client.listMemories(sessionId: session, avatarId: avatar, beforeId: beforeID)
                guard let self, self.accepts(current) else { return }
                guard page.sessionId == session, page.avatarId == avatar else { throw AliceAPIError.invalidResponse }
                guard page.longTerm.status == "ready" else {
                    self.isAvailable = false
                    self.requiresRefresh = true
                    self.statusText = "后端记忆暂不可用，无法确认列表；请稍后刷新。"
                    self.finishRead()
                    return
                }
                let incoming = page.longTerm.items
                guard incoming.allSatisfy({ $0.avatarId == avatar }) else { throw AliceAPIError.invalidResponse }
                if let beforeID {
                    guard let cursor = Int(beforeID), page.longTerm.nextCursor != beforeID,
                          incoming.allSatisfy({ $0.id < cursor }) else { throw AliceAPIError.invalidResponse }
                }
                var refreshNote: String? = nil
                if beforeID == nil {
                    self.items = incoming
                    if self.retainDraftOnRefresh, let pendingID = self.editingID, !self.draft.isEmpty {
                        // NOTE: 409 或未知写入结果后的刷新保留用户草稿，避免提示“草稿保留”却静默清空。
                        if incoming.contains(where: { $0.id == pendingID }) {
                            self.draftWarning = nil
                            refreshNote = "已刷新最新记忆，已保留你的编辑草稿。请核对后再保存更正。"
                        } else {
                            self.editingID = nil
                            self.draftWarning = self.draft
                            refreshNote = "已刷新，但原条目不在当前页；编辑草稿已暂存，请核对后重新编辑或清除。"
                        }
                    } else {
                        self.editingID = nil
                        self.draft = ""
                        self.draftWarning = nil
                    }
                    self.retainDraftOnRefresh = false
                } else {
                    let existingIDs = Set(self.items.map(\.id))
                    self.items += incoming.filter { !existingIDs.contains($0.id) }
                }
                self.uncertainMutation = false
                self.applySummary(page.longTerm)
                self.statusText = refreshNote ?? "已读取 \(self.items.count) 条，共 \(self.totalCount) 条长期记忆。"
                self.finishRead()
            } catch {
                guard let self, self.accepts(current) else { return }
                self.requiresRefresh = true
                self.statusText = "读取失败，现有内容可能已过期。请刷新后再编辑。"
                self.finishRead()
            }
        }
    }

    func beginEdit(_ item: ManagedMemoryItem) {
        guard canEdit, items.contains(where: { $0.id == item.id && $0.version == item.version }) else { return }
        editingID = item.id
        draft = item.content
        draftWarning = nil
        retainDraftOnRefresh = false
    }
    func cancelEdit() {
        guard !isMutating else { return }
        editingID = nil
        draft = ""
        draftWarning = nil
        retainDraftOnRefresh = false
    }
    func saveEdit() {
        guard let id = editingID, let item = items.first(where: { $0.id == id }) else { return }
        let content = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !content.isEmpty, content.utf16.count <= 240 else {
            statusText = "请输入 1–240 个字符以内的记忆；表情等字符可能占两位。"
            return
        }
        mutate(item, content: content)
    }
    func forget(_ item: ManagedMemoryItem) { mutate(item, content: nil) }

    private func mutate(_ item: ManagedMemoryItem, content: String?) {
        guard canEdit, let client,
              items.contains(where: { $0.id == item.id && $0.version == item.version }) else { return }
        let current = revision, session = sessionID, avatar = avatarID
        isMutating = true
        statusText = content == nil ? "正在忘记这条记忆…" : "正在保存更正…"
        task = Task { [weak self] in
            do {
                let result = try await client.mutateMemory(id: item.id, sessionId: session, avatarId: avatar,
                                                          expectedVersion: item.version, content: content)
                guard let self, self.accepts(current) else { return }
                guard result.longTerm.status == "ready", result.longTerm.items.allSatisfy({ $0.avatarId == avatar }),
                      content == nil ? result.deleted == true : result.item?.id == item.id else { throw AliceAPIError.invalidResponse }
                self.items = result.longTerm.items
                self.applySummary(result.longTerm)
                self.editingID = nil
                self.draft = ""
                self.draftWarning = nil
                self.retainDraftOnRefresh = false
                self.uncertainMutation = false
                self.isMutating = false
                self.task = nil
                self.statusText = (content == nil ? "已忘记这条记忆。" : "已更正这条记忆。")
                    + (result.historyReset ? "聊天记录保留；当前角色的临时对话上下文已重置。" : "聊天记录仍保留。")
                self.onMutation?(result)
            } catch {
                guard let self, self.accepts(current) else { return }
                self.isMutating = false
                self.task = nil
                self.requiresRefresh = true
                self.retainDraftOnRefresh = self.editingID != nil && !self.draft.isEmpty
                let conflict: Bool
                switch error {
                case AliceAPIError.httpStatus(409), AliceAPIError.httpFailure(status: 409, code: _): conflict = true
                default: conflict = false
                }
                self.statusText = conflict
                    ? "记忆已被其他客户端修改。草稿保留，请先刷新再更正。"
                    : "写入结果未确认，可能已提交。草稿保留，请先刷新核对；不会自动重试。"
            }
        }
    }

    private func applySummary(_ list: ManagedMemoryList) {
        totalCount = list.totalCount ?? list.count
        nextCursor = list.nextCursor
        ownership = list.ownership
        requiresRefresh = false
        isAvailable = true
    }
    private func finishRead() { isLoading = false; task = nil }
    private func accepts(_ value: UUID) -> Bool { value == revision && !Task.isCancelled && client != nil }
    deinit { task?.cancel() }
}
