import Foundation
import SwiftUI
import PromptPickCore

/// UI 层唯一数据源：包一层 PromptRepository / ConfigStore / AIService，负责发布快照与输入校验。
/// 由主 Agent 维护的共享契约，子 Agent 只调用、不修改公开签名。
@MainActor
public final class AppModel: ObservableObject {
    @Published public private(set) var prompts: [Prompt] = []
    @Published public private(set) var categories: [PromptCategory] = []
    @Published public var config: AppConfig
    @Published public var apiKey: String = ""
    @Published public var lastErrorMessage: String?
    /// 手工拖拽排序（用户对「置顶 / 其余」分组内条目的自定义顺序，存本机 UserDefaults）。
    @Published public private(set) var promptOrder: [UUID] = []

    public let repository: PromptRepository
    public let configStore: ConfigStore

    public init(configStore: ConfigStore = ConfigStore()) throws {
        self.configStore = configStore
        self.config = configStore.config
        self.repository = try PromptRepository(databaseURL: ConfigStore.defaultDatabaseURL)
        try repository.seedExamplesIfNeeded()
        self.apiKey = configStore.loadAPIKey()
        self.loadPromptOrder()
        refresh()
    }

    // MARK: - Manual Order

    private let promptOrderKey = "PromptPick.promptOrder.v1"

    private func loadPromptOrder() {
        let raw = UserDefaults.standard.stringArray(forKey: promptOrderKey) ?? []
        promptOrder = raw.compactMap { UUID(uuidString: $0) }
    }

    public func savePromptOrder(_ orderedIDs: [UUID]) {
        promptOrder = orderedIDs
        UserDefaults.standard.set(orderedIDs.map { $0.uuidString }, forKey: promptOrderKey)
    }

    public func refresh() {
        prompts = repository.prompts
        categories = repository.categories.sorted { $0.sortOrder < $1.sortOrder }
    }

    private func mutate(_ block: () throws -> Void) {
        do {
            try block()
            refresh()
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    // MARK: - Prompt CRUD

    @discardableResult
    public func createPrompt(
        title: String,
        description: String,
        body: String,
        categoryID: UUID?,
        tags: [String],
        pinned: Bool
    ) -> Prompt? {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedDesc = description.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            lastErrorMessage = "给这条 Prompt 起个名字"
            return nil
        }
        guard trimmedTitle.count <= 80 else {
            lastErrorMessage = "名称最多 80 个字，现在是 \(trimmedTitle.count) 个"
            return nil
        }
        guard !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            lastErrorMessage = "正文不能为空"
            return nil
        }
        let now = Date()
        let prompt = Prompt(
            title: trimmedTitle,
            description: cleanedDesc,
            body: body,
            categoryID: categoryID,
            tags: normalizeTags(tags),
            pinned: pinned,
            createdAt: now,
            updatedAt: now
        )
        do {
            try repository.addPrompt(prompt)
            refresh()
            return prompt
        } catch {
            lastErrorMessage = error.localizedDescription
            return nil
        }
    }

    public func updatePrompt(_ prompt: Prompt) {
        var p = prompt
        p.title = p.title.trimmingCharacters(in: .whitespacesAndNewlines)
        p.description = p.description.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        p.tags = normalizeTags(p.tags)
        p.updatedAt = Date()
        mutate { try repository.updatePrompt(p) }
    }

    public func deletePrompt(id: UUID) {
        mutate { try repository.deletePrompt(id: id) }
    }

    public func togglePin(id: UUID) {
        guard let p = prompt(id: id) else { return }
        var updated = p
        updated.pinned.toggle()
        updated.updatedAt = Date()
        mutate { try repository.updatePrompt(updated) }
    }

    public func setPromptsExampleFalse() { /* no-op: flag is managed by repository */ }

    public func deleteExamplePrompts() {
        for p in prompts where p.isExample {
            mutate { try repository.deletePrompt(id: p.id) }
        }
    }

    public func recordUse(id: UUID) {
        mutate { try repository.recordUse(id: id) }
    }

    private func normalizeTags(_ tags: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for raw in tags {
            let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
            guard !t.isEmpty else { continue }
            let key = t.lowercased()
            if seen.insert(key).inserted { out.append(t) }
        }
        return Array(out.prefix(12))
    }

    public func prompt(id: UUID) -> Prompt? {
        prompts.first { $0.id == id }
    }

    // MARK: - Categories

    @discardableResult
    public func createCategory(name: String) -> PromptCategory? {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let reserved = ["全部", "置顶", "最近使用", "未分类"]
        guard (1...20).contains(n.count) else {
            lastErrorMessage = "分类名需要 1~20 个字"
            return nil
        }
        guard !reserved.contains(n) else {
            lastErrorMessage = "「\(n)」是保留名称，换一个吧"
            return nil
        }
        guard !categories.contains(where: { $0.name.lowercased() == n.lowercased() }) else {
            lastErrorMessage = "已经有同名分类了"
            return nil
        }
        let category = PromptCategory(name: n, sortOrder: (categories.map(\.sortOrder).max() ?? -1) + 1)
        do {
            try repository.addCategory(category)
            refresh()
            return category
        } catch {
            lastErrorMessage = error.localizedDescription
            return nil
        }
    }

    @discardableResult
    public func renameCategory(id: UUID, name: String) -> Bool {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let reserved = ["全部", "置顶", "最近使用", "未分类"]
        guard (1...20).contains(n.count) else {
            lastErrorMessage = "分类名需要 1~20 个字"
            return false
        }
        guard !reserved.contains(n) else {
            lastErrorMessage = "「\(n)」是保留名称，换一个吧"
            return false
        }
        guard !categories.contains(where: { $0.id != id && $0.name.lowercased() == n.lowercased() }) else {
            lastErrorMessage = "已经有同名分类了"
            return false
        }
        guard var category = categories.first(where: { $0.id == id }) else { return false }
        category.name = n
        do {
            try repository.updateCategory(category)
            refresh()
            return true
        } catch {
            lastErrorMessage = error.localizedDescription
            return false
        }
    }

    public func deleteCategory(id: UUID) {
        mutate { try repository.deleteCategory(id: id) }
    }

    public func reorderCategories(_ orderedIDs: [UUID]) {
        mutate { try repository.reorderCategories(orderedIDs) }
    }

    public func categoryName(for id: UUID?) -> String {
        guard let id else { return "未分类" }
        return categories.first { $0.id == id }?.name ?? "未分类"
    }

    // MARK: - Search

    public func search(_ query: String) -> [SearchHit] {
        repository.search(query)
    }

    // MARK: - Import / Export

    public func exportData() throws -> Data {
        try repository.exportData()
    }

    @discardableResult
    public func importData(_ data: Data, mode: ImportMode) throws -> ImportReport {
        let report = try repository.importData(data, mode: mode)
        refresh()
        return report
    }

    // MARK: - Config & AI

    public func saveConfig() {
        let snapshot = config
        configStore.config = snapshot
        config = configStore.config
    }

    public func updateAIConfig(_ ai: AIConfig) {
        var updated = config
        updated.ai = ai
        config = updated
        configStore.config = updated
    }

    public func saveAPIKey(_ key: String) {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        apiKey = trimmed
        configStore.saveAPIKey(trimmed)
    }

    public func testAIConnection() async throws {
        let service = AIService(config: config.ai)
        try await service.testConnection(apiKey: apiKey)
    }

    public func recommendAI(for query: String) async throws -> [AIRec] {
        let service = AIService(config: config.ai)
        return try await service.recommend(query: query, prompts: prompts, categories: categories, apiKey: apiKey)
    }
}
