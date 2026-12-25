import SwiftUI

struct MemoryManagementView: View {
    @ObservedObject var viewModel: ChatViewModel
    @ObservedObject var manager: MemoryManagementViewModel
    @State private var pendingForget: ManagedMemoryItem?

    var body: some View {
        List {
            Section {
                Text(manager.sharingDescription)
                Text("关闭记忆只影响之后对话的记忆使用与保存，不删除已存条目。更正或忘记后聊天记录保留，当前角色的临时对话上下文会重置。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if !viewModel.memoryEnabled {
                    Text("当前对话记忆已关闭；仍可查看、更正或忘记已保存的记忆。")
                        .font(.caption)
                }
                Text(manager.statusText)
                    .accessibilityLabel("记忆状态：\(manager.statusText)")
                if manager.isLoading || manager.isMutating { ProgressView() }
                Button("刷新记忆") { manager.refresh() }
                    .disabled(!manager.canRefresh)
                if manager.editingID == nil, let recovered = manager.draftWarning, !recovered.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("暂存草稿（原条目不在当前页）：")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(recovered)
                            .textSelection(.enabled)
                        Button("清除暂存") { manager.clearDraftWarning() }
                            .font(.caption)
                    }
                    .padding(.vertical, 4)
                }
            }

            Section("\(viewModel.selectedPersona.name) 的长期记忆") {
                ForEach(manager.items) { item in
                    VStack(alignment: .leading, spacing: 10) {
                        Text(item.profileId == nil ? "历史记忆 · \(item.scope)" : "当前角色 · 跨会话")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        if manager.editingID == item.id {
                            TextField("更正记忆", text: $manager.draft, axis: .vertical)
                                .lineLimit(2...6)
                                .disabled(manager.isMutating || manager.requiresRefresh)
                            HStack {
                                Button("保存更正") { manager.saveEdit() }.disabled(!manager.canEdit)
                                Button("取消编辑") { manager.cancelEdit() }.disabled(manager.isMutating)
                            }
                        } else {
                            Text(item.content)
                                .textSelection(.enabled)
                            HStack {
                                Button("更正") { manager.beginEdit(item) }
                                Button("忘记", role: .destructive) { pendingForget = item }
                            }
                            .disabled(!manager.canEdit)
                        }
                    }
                    .buttonStyle(.borderless)
                    .padding(.vertical, 4)
                }
                if manager.isAvailable && manager.items.isEmpty {
                    Text("当前角色没有已保存的长期记忆。")
                        .foregroundStyle(.secondary)
                }
                if manager.nextCursor != nil {
                    Button("加载更多") { manager.loadMore() }.disabled(!manager.canLoadMore)
                }
            }
        }
        .navigationTitle("管理记忆")
        .onAppear { viewModel.openMemoryManagement() }
        .onDisappear { viewModel.closeMemoryManagement() }
        .confirmationDialog("忘记这条长期记忆？", isPresented: Binding(
            get: { pendingForget != nil }, set: { if !$0 { pendingForget = nil } }
        ), titleVisibility: .visible) {
            Button("忘记", role: .destructive) {
                if let item = pendingForget { manager.forget(item) }
                pendingForget = nil
            }
            Button("取消", role: .cancel) { pendingForget = nil }
        } message: {
            Text("聊天记录保留；当前角色的临时对话上下文会重置。")
        }
    }
}
