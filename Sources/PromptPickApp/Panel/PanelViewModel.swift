import Combine
import Foundation
import PromptPickCore

struct AIRecCard: Identifiable, Equatable {
    let prompt: Prompt
    let reason: String
    var id: UUID { prompt.id }
}

enum PanelMode: Equatable {
    case browse
    case ai
}

enum AIState: Equatable {
    case idle
    case loading
    case results([AIRecCard])
    case empty
    case error(String)
    case unconfigured
}

struct PanelSection: Identifiable {
    let id: String
    let title: String?
    let prompts: [Prompt]
}

/// 面板内联新建/编辑表单状态。isDirty 由打开时的基线快照推导。
struct PromptEditorState {
    var editingID: UUID?
    var title: String
    var description: String
    var body: String
    var categoryID: UUID?
    var pinned: Bool
    var errorMessage: String?

    private let baselineTitle: String
    private let baselineDescription: String
    private let baselineBody: String
    private let baselineCategoryID: UUID?
    private let baselinePinned: Bool

    init(
        editingID: UUID? = nil,
        title: String = "",
        description: String = "",
        body: String = "",
        categoryID: UUID? = nil,
        pinned: Bool = false
    ) {
        self.editingID = editingID
        self.title = title
        self.description = description
        self.body = body
        self.categoryID = categoryID
        self.pinned = pinned
        self.errorMessage = nil
        baselineTitle = title
        baselineDescription = description
        baselineBody = body
        baselineCategoryID = categoryID
        baselinePinned = pinned
    }

    var isNew: Bool { editingID == nil }

    var isDirty: Bool {
        title != baselineTitle
            || description != baselineDescription
            || body != baselineBody
            || categoryID != baselineCategoryID
            || pinned != baselinePinned
    }
}

@MainActor
final class PanelViewModel: ObservableObject {

    @Published var mode: PanelMode = .browse
    @Published var query: String = "" {
        didSet {
            if oldValue == query { return }
            hintMessage = nil
            if mode == .ai && query != aiQuery {
                aiTask?.cancel(); aiTask = nil
                mode = .browse
                aiState = .idle
                aiQuery = ""
            }
            recompute()
        }
    }
    @Published var selectedCategoryID: UUID? {
        didSet {
            if oldValue == selectedCategoryID { return }
            if mode == .ai {
                aiTask?.cancel(); aiTask = nil
                mode = .browse
                aiState = .idle
                aiQuery = ""
            }
            recompute()
            selectFirst()
        }
    }
    @Published private(set) var selectedPromptID: UUID?
    @Published private(set) var aiState: AIState = .idle
    @Published private(set) var aiQuery: String = ""
    @Published var hintMessage: String?
    @Published var focusToken: Int = 0
    @Published var toast: String?

    @Published private(set) var browseSections: [PanelSection] = []
    @Published private(set) var searchHitCount: Int = 0

    /// 内联编辑/新建表单（非 nil 时整块内容区切到表单）。
    @Published var editor: PromptEditorState?
    /// 编辑器首字段聚焦信号。
    @Published var editorToken: Int = 0
    /// 放弃未保存改动的内联确认开关。
    @Published var confirmDiscardEditor: Bool = false
    /// 设置页签（非 nil 时整块内容区切到设置）。
    @Published var settingsTab: SettingsTab?
    /// 分类条内联输入（新建/重命名）进行中：期间键盘归输入框，本地监听放行。
    @Published var isCategoryInputActive: Bool = false
    /// 待二次确认删除的分类。
    @Published var pendingDeleteCategory: PromptCategory?
    /// 待二次确认删除的编辑中条目。
    @Published var confirmDeletePrompt: Bool = false
    /// 编辑 dirty 时点选其他行、待确认放弃后切换到的条目。
    @Published var pendingSelectPromptID: UUID?

    /// 选中条目交付：传原文 body，由 PanelController 复制到剪贴板并记录使用。
    var onUse: ((Prompt, String) -> Void)?

    let model: AppModel

    private var aiTask: Task<Void, Never>?
    private var flatBrowsePrompts: [Prompt] = []
    private var promptsByID: [UUID: Prompt] = [:]
    private var cancellables = Set<AnyCancellable>()
    private var toastToken = 0

    init(model: AppModel) {
        self.model = model
        promptsByID = Dictionary(uniqueKeysWithValues: model.prompts.map { ($0.id, $0) })
        recompute()
        selectFirst()
        model.objectWillChange
            .sink { [weak self] _ in
                DispatchQueue.main.async { [weak self] in
                    self?.refreshFromModel()
                }
            }
            .store(in: &cancellables)
    }

    // MARK: - 派生状态

    var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var categoryOptions: [(id: UUID?, name: String)] {
        [(id: nil, name: "全部")] + model.categories.map { (id: Optional($0.id), name: $0.name) }
    }

    var isLibraryEmpty: Bool { model.prompts.isEmpty }

    var isSearching: Bool { mode == .browse && !trimmedQuery.isEmpty }

    var flatPrompts: [Prompt] {
        switch mode {
        case .ai:
            if case .results(let cards) = aiState { return cards.map(\.prompt) }
            return []
        case .browse:
            return flatBrowsePrompts
        }
    }

    var selectedPrompt: Prompt? {
        if let selectedPromptID, let p = promptsByID[selectedPromptID] { return p }
        return flatPrompts.first
    }

    func prompt(id: UUID) -> Prompt? { promptsByID[id] }

    func categoryName(for prompt: Prompt) -> String {
        model.categoryName(for: prompt.categoryID)
    }

    var aiCards: [AIRecCard] {
        if case .results(let cards) = aiState { return cards }
        return []
    }

    func aiReason(for promptID: UUID) -> String? {
        aiCards.first { $0.prompt.id == promptID }?.reason
    }

    var isAIConfigured: Bool {
        let ai = model.config.ai
        let base = ai.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let modelName = ai.model.trimmingCharacters(in: .whitespacesAndNewlines)
        if base.isEmpty || modelName.isEmpty { return false }
        if model.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let lower = base.lowercased()
            if !lower.contains("localhost") && !lower.contains("127.0.0.1") { return false }
        }
        return true
    }

    // MARK: - 呼出重置

    func resetForShow(prefill: String? = nil) {
        aiTask?.cancel(); aiTask = nil
        mode = .browse
        aiState = .idle
        aiQuery = ""
        editor = nil
        confirmDiscardEditor = false
        confirmDeletePrompt = false
        pendingSelectPromptID = nil
        settingsTab = nil
        pendingDeleteCategory = nil
        isCategoryInputActive = false
        selectedCategoryID = nil
        hintMessage = nil
        toast = nil
        query = prefill ?? ""
        recompute()
        selectFirst()
        focusToken += 1
    }

    /// 面板 hide 时清除编辑/设置临时视图，搜索状态（query/选中）保留。
    func clearTransientViews() {
        editor = nil
        confirmDiscardEditor = false
        confirmDeletePrompt = false
        pendingSelectPromptID = nil
        settingsTab = nil
        pendingDeleteCategory = nil
        isCategoryInputActive = false
    }

    func cancelAI() {
        aiTask?.cancel(); aiTask = nil
    }

    func focusSearch() { focusToken += 1 }

    // MARK: - 选择

    func select(id: UUID) {
        guard promptsByID[id] != nil else { return }
        if let editor, editor.editingID != id {
            if editor.isDirty {
                pendingSelectPromptID = id
                confirmDiscardEditor = true
                return
            }
            // 无改动：切行即退出编辑（新建草稿直接丢弃）
            self.editor = nil
            confirmDiscardEditor = false
            confirmDeletePrompt = false
            pendingSelectPromptID = nil
        }
        selectedPromptID = id
    }

    /// 列表行 pin 按钮：切换置顶并立即重分组（selection 尽量保留）。
    func togglePin(id: UUID) {
        model.togglePin(id: id)
        recompute()
        if editor?.editingID == id {
            editor?.pinned = model.prompt(id: id)?.pinned ?? editor?.pinned ?? false
        }
    }

    func moveSelection(by delta: Int) {
        let list = flatPrompts
        guard !list.isEmpty else { return }
        let currentID = selectedPromptID ?? list.first?.id
        let currentIndex = list.firstIndex { $0.id == currentID } ?? 0
        let next = min(max(currentIndex + delta, 0), list.count - 1)
        select(id: list[next].id)
    }

    func selectFirst() {
        if let first = flatPrompts.first {
            selectedPromptID = first.id
        } else {
            selectedPromptID = nil
        }
    }

    func selectCategory(_ id: UUID?) {
        selectedCategoryID = id
    }

    // MARK: - 设置（面板内嵌）

    func openSettings(_ tab: SettingsTab = .general) {
        editor = nil
        confirmDiscardEditor = false
        settingsTab = tab
    }

    func closeSettings() {
        settingsTab = nil
    }

    // MARK: - 内联新建/编辑

    func startNewPrompt(prefillDescription: String? = nil) {
        guard editor == nil else { return }
        let desc = prefillDescription.map { String($0.prefix(120)) } ?? ""
        editor = PromptEditorState(
            editingID: nil,
            title: "",
            description: desc,
            body: "",
            categoryID: selectedCategoryID,
            pinned: false
        )
        confirmDiscardEditor = false
        confirmDeletePrompt = false
        pendingSelectPromptID = nil
        editorToken += 1
    }

    func startEdit(promptID: UUID? = nil) {
        guard editor == nil else { return }
        let target: Prompt?
        if let promptID {
            target = prompt(id: promptID) ?? model.prompt(id: promptID)
        } else {
            target = selectedPrompt
        }
        guard let p = target else { return }
        editor = PromptEditorState(
            editingID: p.id,
            title: p.title,
            description: p.description,
            body: p.body,
            categoryID: p.categoryID,
            pinned: p.pinned
        )
        confirmDiscardEditor = false
        confirmDeletePrompt = false
        pendingSelectPromptID = nil
        editorToken += 1
    }

    func cancelEditor() {
        guard let editor else { return }
        if editor.isDirty {
            confirmDiscardEditor = true
            return
        }
        discardEditor()
    }

    func discardEditor() {
        let pending = pendingSelectPromptID
        editor = nil
        confirmDiscardEditor = false
        confirmDeletePrompt = false
        pendingSelectPromptID = nil
        if let pending {
            selectedPromptID = pending
        }
    }

    /// 编辑器内删除当前条目（已二次确认后调用）。
    func deleteEditingPrompt() {
        guard let editingID = editor?.editingID else { return }
        model.deletePrompt(id: editingID)
        editor = nil
        confirmDeletePrompt = false
        confirmDiscardEditor = false
        pendingSelectPromptID = nil
        recompute()
        showToast("已删除")
    }

    /// 置顶/其余分组内拖拽排序：基于全量分组（忽略分类筛选）重排，
    /// 再合并进全局 promptOrder 持久化，隐藏条目顺序不乱。
    func reorderPrompt(draggedID: UUID, before targetID: UUID, inSectionID sectionID: String) {
        guard sectionID == "pinned" || sectionID == "rest", draggedID != targetID else { return }
        func inSection(_ p: Prompt) -> Bool {
            sectionID == "pinned" ? p.pinned : (!p.pinned && p.lastUsedAt == nil)
        }
        let orderIndex = Self.orderIndexMap(model.promptOrder)
        var group = model.prompts.filter(inSection)
            .sorted { Self.byPromptOrder($0, $1, orderIndex) }
        guard let from = group.firstIndex(where: { $0.id == draggedID }),
              let to = group.firstIndex(where: { $0.id == targetID })
        else { return }
        let dragged = group.remove(at: from)
        let insertAt = from < to ? to - 1 : to
        group.insert(dragged, at: insertAt)
        let groupIDs = group.map(\.id)
        let groupSet = Set(groupIDs)
        var newOrder = groupIDs
        var seen = groupSet
        for id in model.promptOrder where !seen.contains(id) {
            newOrder.append(id)
            seen.insert(id)
        }
        for p in model.prompts where !seen.contains(p.id) {
            newOrder.append(p.id)
            seen.insert(p.id)
        }
        model.savePromptOrder(newOrder)
        recompute()
    }

    static func orderIndexMap(_ order: [UUID]) -> [UUID: Int] {
        var map: [UUID: Int] = [:]
        for (index, id) in order.enumerated() where map[id] == nil {
            map[id] = index
        }
        return map
    }

    static func byPromptOrder(_ a: Prompt, _ b: Prompt, _ order: [UUID: Int]) -> Bool {
        let ia = order[a.id] ?? Int.max
        let ib = order[b.id] ?? Int.max
        if ia != ib { return ia < ib }
        return a.updatedAt > b.updatedAt
    }

    func saveEditor() {
        guard var draft = editor else { return }
        let title = draft.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if title.isEmpty {
            draft.errorMessage = "给这条 Prompt 起个名字"
            editor = draft
            return
        }
        if title.count > 80 {
            draft.errorMessage = "名称最多 80 个字，现在是 \(title.count) 个"
            editor = draft
            return
        }
        if draft.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            draft.errorMessage = "正文不能为空"
            editor = draft
            return
        }

        let saved: Prompt?
        let isNew = draft.isNew
        if let editingID = draft.editingID {
            guard var existing = model.prompt(id: editingID) else {
                draft.errorMessage = "这条 Prompt 已经不在了"
                editor = draft
                return
            }
            existing.title = title
            existing.description = draft.description
            existing.body = draft.body
            existing.categoryID = draft.categoryID
            existing.pinned = draft.pinned
            model.updatePrompt(existing)
            saved = model.prompt(id: editingID)
        } else {
            saved = model.createPrompt(
                title: title,
                description: draft.description,
                body: draft.body,
                categoryID: draft.categoryID,
                tags: [],
                pinned: draft.pinned
            )
            if saved == nil {
                draft.errorMessage = model.lastErrorMessage ?? "没保存上，再试试"
                editor = draft
                return
            }
        }
        guard let saved else {
            draft.errorMessage = model.lastErrorMessage ?? "没保存上，再试试"
            editor = draft
            return
        }

        editor = nil
        confirmDiscardEditor = false
        confirmDeletePrompt = false
        pendingSelectPromptID = nil
        mode = .browse
        aiState = .idle
        aiQuery = ""
        query = ""
        selectedCategoryID = saved.categoryID
        recompute()
        selectedPromptID = saved.id
        showToast(isNew ? "已新建" : "已保存")
    }

    // MARK: - 分类管理（面板内）

    func promptCount(inCategory categoryID: UUID) -> Int {
        model.prompts.filter { $0.categoryID == categoryID }.count
    }

    @discardableResult
    func createCategoryFromBar(name: String) -> Bool {
        let created = model.createCategory(name: name)
        if let created {
            selectedCategoryID = created.id
            return true
        }
        let message = model.lastErrorMessage ?? "分类没建上"
        if !query.isEmpty { hintMessage = message }
        showToast(message)
        return false
    }

    @discardableResult
    func renameCategoryFromBar(id: UUID, name: String) -> Bool {
        if model.renameCategory(id: id, name: name) { return true }
        showToast(model.lastErrorMessage ?? "改名失败")
        return false
    }

    func deleteCategoryFromBar(id: UUID) {
        pendingDeleteCategory = nil
        if selectedCategoryID == id {
            selectedCategoryID = nil
        }
        if editor?.categoryID == id {
            editor?.categoryID = nil
        }
        model.deleteCategory(id: id)
        recompute()
    }

    func reorderCategory(draggedID: UUID, before targetID: UUID) {
        guard draggedID != targetID else { return }
        var ids = model.categories.map(\.id)
        guard let from = ids.firstIndex(of: draggedID),
              let to = ids.firstIndex(of: targetID)
        else { return }
        ids.remove(at: from)
        let insertAt = from < to ? to - 1 : to
        ids.insert(draggedID, at: insertAt)
        model.reorderCategories(ids)
    }

    // MARK: - 使用（纯复制原文）

    func useSelected() {
        guard let p = selectedPrompt else { return }
        onUse?(p, p.body)
    }

    // MARK: - 计算结果

    private func refreshFromModel() {
        if mode == .ai, case .results(let cards) = aiState {
            let alive = cards.filter { model.prompt(id: $0.prompt.id) != nil }
            aiState = alive.isEmpty ? .empty : .results(alive)
            if let sel = selectedPromptID, !alive.contains(where: { $0.prompt.id == sel }) {
                selectedPromptID = alive.first?.prompt.id
            }
        }
        recompute()
    }

    func recompute() {
        promptsByID = Dictionary(uniqueKeysWithValues: model.prompts.map { ($0.id, $0) })
        if let cat = selectedCategoryID, !model.categories.contains(where: { $0.id == cat }) {
            selectedCategoryID = nil
        }
        // AI 结果里的 prompt 用最新快照刷新
        if case .results(let cards) = aiState {
            let refreshed = cards.compactMap { card -> AIRecCard? in
                guard let p = promptsByID[card.prompt.id] else { return nil }
                return AIRecCard(prompt: p, reason: card.reason)
            }
            if refreshed != cards { aiState = refreshed.isEmpty ? .empty : .results(refreshed) }
        }

        let filtered: [Prompt]
        if let cat = selectedCategoryID {
            filtered = model.prompts.filter { $0.categoryID == cat }
        } else {
            filtered = model.prompts
        }

        if trimmedQuery.isEmpty {
            searchHitCount = 0
            let orderIndex = Self.orderIndexMap(model.promptOrder)
            let pinned = filtered.filter(\.pinned)
                .sorted { Self.byPromptOrder($0, $1, orderIndex) }
            let recent = filtered.filter { !$0.pinned && $0.lastUsedAt != nil }
                .sorted { ($0.lastUsedAt ?? .distantPast) > ($1.lastUsedAt ?? .distantPast) }
            let rest = filtered.filter { !$0.pinned && $0.lastUsedAt == nil }
                .sorted { Self.byPromptOrder($0, $1, orderIndex) }
            var sections: [PanelSection] = []
            if !pinned.isEmpty { sections.append(PanelSection(id: "pinned", title: "置顶", prompts: pinned)) }
            if !recent.isEmpty { sections.append(PanelSection(id: "recent", title: "最近使用", prompts: recent)) }
            if !rest.isEmpty { sections.append(PanelSection(id: "rest", title: "其余", prompts: rest)) }
            browseSections = sections
            flatBrowsePrompts = sections.flatMap(\.prompts)
        } else {
            let hits = model.search(query).filter { hit in
                selectedCategoryID == nil || hit.prompt.categoryID == selectedCategoryID
            }
            // search 的索引可能比快照旧，以 promptsByID 为准刷新
            let prompts = hits.compactMap { promptsByID[$0.prompt.id] }
            searchHitCount = prompts.count
            browseSections = prompts.isEmpty ? [] : [PanelSection(id: "search", title: nil, prompts: prompts)]
            flatBrowsePrompts = prompts
        }

        if mode == .browse {
            if let sel = selectedPromptID, !flatBrowsePrompts.contains(where: { $0.id == sel }) {
                selectedPromptID = flatBrowsePrompts.first?.id
            } else if selectedPromptID == nil {
                selectedPromptID = flatBrowsePrompts.first?.id
            }
        }
    }

    // MARK: - AI

    func triggerAI() {
        if trimmedQuery.isEmpty {
            hintMessage = "先说说你要做什么，再按 Tab"
            return
        }
        guard isAIConfigured else {
            aiQuery = query
            mode = .ai
            aiState = .unconfigured
            return
        }
        aiTask?.cancel()
        aiQuery = query
        mode = .ai
        aiState = .loading
        let q = query
        aiTask = Task { [weak self] in
            guard let self else { return }
            do {
                let recs = try await self.model.recommendAI(for: q)
                if Task.isCancelled { return }
                var seen = Set<UUID>()
                var cards: [AIRecCard] = []
                for rec in recs {
                    guard seen.insert(rec.promptID).inserted,
                          let p = self.model.prompt(id: rec.promptID)
                    else { continue }
                    cards.append(AIRecCard(prompt: p, reason: rec.reason))
                    if cards.count >= 3 { break }
                }
                self.aiState = cards.isEmpty ? .empty : .results(cards)
                if let first = cards.first { self.selectedPromptID = first.prompt.id }
            } catch {
                if Task.isCancelled { return }
                if let aiError = error as? AIServiceError, aiError == .cancelled { return }
                self.aiState = .error(error.localizedDescription)
            }
        }
    }

    func exitAI(restoreQuery: Bool = true) {
        aiTask?.cancel(); aiTask = nil
        let restore = restoreQuery ? (aiQuery.isEmpty ? query : aiQuery) : query
        mode = .browse
        aiState = .idle
        aiQuery = ""
        if restore != query {
            query = restore // didSet 正常路径（mode 已是 browse，不会再触发退出）
        } else {
            recompute()
            selectFirst()
        }
    }

    func retryAI() { triggerAI() }

    // MARK: - 提示

    func showHint(_ message: String) {
        hintMessage = message
    }

    func showToast(_ message: String) {
        toastToken += 1
        let token = toastToken
        toast = message
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            guard let self, self.toastToken == token, !Task.isCancelled else { return }
            self.toast = nil
        }
    }
}
