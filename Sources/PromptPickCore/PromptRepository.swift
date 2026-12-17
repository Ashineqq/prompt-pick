import Foundation
import SQLite3

public final class PromptRepository: @unchecked Sendable {
    public private(set) var prompts: [Prompt] = []
    public private(set) var categories: [PromptCategory] = []
    public let searchIndex = SearchIndex()

    private let databaseURL: URL
    private let lock = NSLock()
    private var db: OpaquePointer?
    private static let currentVersion = 1
    private static let seededMetaKey = "seeded_examples_v1"

    // MARK: - Errors

    static func makeError(_ message: String, code: Int = 1) -> Error {
        NSError(domain: "PromptPick", code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }

    // MARK: - Init / schema

    public init(databaseURL: URL) throws {
        self.databaseURL = databaseURL
        let parent = databaseURL.deletingLastPathComponent()
        let existed = FileManager.default.fileExists(atPath: parent.path)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if !existed {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path)
        }
        var handle: OpaquePointer?
        let rc = sqlite3_open_v2(parent.pathComponents.isEmpty ? databaseURL.path : databaseURL.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard rc == SQLITE_OK, let handle else {
            let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            if let handle { sqlite3_close(handle) }
            throw Self.makeError("打不开本地数据库：\(msg)")
        }
        db = handle
        do {
            try exec("PRAGMA journal_mode=WAL;")
            try exec("PRAGMA foreign_keys=ON;")
            let version = try readUserVersion()
            if version > Self.currentVersion {
                sqlite3_close(db); db = nil
                throw Self.makeError("本地数据库版本（\(version)）比这个 App 支持的更新，请先升级 PromptPick。")
            }
            try createTablesIfNeeded()
            if version == 0 {
                try exec("PRAGMA user_version = \(Self.currentVersion);")
            }
            try loadLocked()
            rebuildIndexLocked()
        } catch {
            if let db { sqlite3_close(db); self.db = nil }
            throw error
        }
    }

    deinit {
        if let db { sqlite3_close(db) }
    }

    private func readUserVersion() throws -> Int {
        guard let stmt = try prepare("PRAGMA user_version;") else { return 0 }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int(stmt, 0))
    }

    private func createTablesIfNeeded() throws {
        try exec("""
        CREATE TABLE IF NOT EXISTS categories (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            name_norm TEXT NOT NULL UNIQUE,
            sort_order INTEGER NOT NULL,
            created_at REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS prompts (
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            description TEXT NOT NULL,
            body TEXT NOT NULL,
            category_id TEXT REFERENCES categories(id) ON DELETE SET NULL,
            pinned INTEGER NOT NULL,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            last_used_at REAL,
            use_count INTEGER NOT NULL,
            is_example INTEGER NOT NULL
        );
        CREATE TABLE IF NOT EXISTS tags (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL,
            name_norm TEXT NOT NULL UNIQUE
        );
        CREATE TABLE IF NOT EXISTS prompt_tags (
            prompt_id TEXT NOT NULL REFERENCES prompts(id) ON DELETE CASCADE,
            tag_id INTEGER NOT NULL REFERENCES tags(id) ON DELETE CASCADE,
            position INTEGER NOT NULL,
            PRIMARY KEY (prompt_id, tag_id)
        );
        CREATE TABLE IF NOT EXISTS meta (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
        );
        CREATE INDEX IF NOT EXISTS idx_prompts_category ON prompts(category_id);
        CREATE INDEX IF NOT EXISTS idx_prompts_pinned ON prompts(pinned);
        CREATE INDEX IF NOT EXISTS idx_prompts_last_used ON prompts(last_used_at);
        CREATE INDEX IF NOT EXISTS idx_prompts_updated ON prompts(updated_at);
        """)
    }

    // MARK: - SQLite helpers (call with lock held after init)

    private func exec(_ sql: String) throws {
        guard let db else { throw Self.makeError("数据库未打开") }
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(db))
            if let errMsg { sqlite3_free(errMsg) }
            throw Self.makeError("数据库操作失败：\(msg)")
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer? {
        guard let db else { throw Self.makeError("数据库未打开") }
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK else {
            throw Self.makeError("数据库操作失败：\(String(cString: sqlite3_errmsg(db)))")
        }
        return stmt
    }

    private func bindText(_ stmt: OpaquePointer, _ idx: Int32, _ value: String) {
        sqlite3_bind_text(stmt, idx, value, -1, SQLITE_TRANSIENT)
    }
    private func bindNullableText(_ stmt: OpaquePointer, _ idx: Int32, _ value: String?) {
        if let value { sqlite3_bind_text(stmt, idx, value, -1, SQLITE_TRANSIENT) }
        else { sqlite3_bind_null(stmt, idx) }
    }
    private func bindDouble(_ stmt: OpaquePointer, _ idx: Int32, _ value: Double) {
        sqlite3_bind_double(stmt, idx, value)
    }
    private func bindNullableDouble(_ stmt: OpaquePointer, _ idx: Int32, _ value: Double?) {
        if let value { sqlite3_bind_double(stmt, idx, value) } else { sqlite3_bind_null(stmt, idx) }
    }
    private func bindInt(_ stmt: OpaquePointer, _ idx: Int32, _ value: Int) {
        sqlite3_bind_int64(stmt, idx, Int64(value))
    }

    private func columnText(_ stmt: OpaquePointer, _ idx: Int32) -> String {
        guard let ptr = sqlite3_column_text(stmt, idx) else { return "" }
        return String(cString: ptr)
    }
    private func columnNullableText(_ stmt: OpaquePointer, _ idx: Int32) -> String? {
        if sqlite3_column_type(stmt, idx) == SQLITE_NULL { return nil }
        return columnText(stmt, idx)
    }
    private func columnDouble(_ stmt: OpaquePointer, _ idx: Int32) -> Double { sqlite3_column_double(stmt, idx) }
    private func columnNullableDouble(_ stmt: OpaquePointer, _ idx: Int32) -> Double? {
        if sqlite3_column_type(stmt, idx) == SQLITE_NULL { return nil }
        return sqlite3_column_double(stmt, idx)
    }
    private func columnInt(_ stmt: OpaquePointer, _ idx: Int32) -> Int { Int(sqlite3_column_int64(stmt, idx)) }

    private func begin() throws { try exec("BEGIN IMMEDIATE;") }
    private func commit() throws { try exec("COMMIT;") }
    private func rollback() { try? exec("ROLLBACK;") }

    private func withTransaction(_ block: () throws -> Void) throws {
        try begin()
        do {
            try block()
            try commit()
        } catch {
            rollback()
            throw error
        }
    }

    // MARK: - Tag / name helpers

    static func nameNorm(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func cleanTags(_ tags: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for raw in tags {
            var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            while t.hasPrefix("#") { t = String(t.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines) }
            guard !t.isEmpty else { continue }
            let key = t.lowercased()
            if seen.insert(key).inserted { out.append(t) }
            if out.count >= 12 { break }
        }
        return out
    }

    private func tagIDLocked(name: String) throws -> Int64 {
        let norm = Self.nameNorm(name)
        if let stmt = try prepare("SELECT id FROM tags WHERE name_norm = ?;") {
            defer { sqlite3_finalize(stmt) }
            bindText(stmt, 1, norm)
            if sqlite3_step(stmt) == SQLITE_ROW {
                return sqlite3_column_int64(stmt, 0)
            }
        }
        guard let stmt = try prepare("INSERT INTO tags(name, name_norm) VALUES(?, ?);") else { throw Self.makeError("标签写入失败") }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, name)
        bindText(stmt, 2, norm)
        if sqlite3_step(stmt) != SQLITE_DONE { throw Self.makeError("标签写入失败：\(String(cString: sqlite3_errmsg(db!)))") }
        return sqlite3_last_insert_rowid(db!)
    }

    private func syncTagsLocked(prompt: Prompt) throws {
        guard let stmt = try prepare("DELETE FROM prompt_tags WHERE prompt_id = ?;") else { return }
        bindText(stmt, 1, prompt.id.uuidString)
        if sqlite3_step(stmt) != SQLITE_DONE { sqlite3_finalize(stmt); throw Self.makeError("标签更新失败") }
        sqlite3_finalize(stmt)
        for (pos, tag) in prompt.tags.enumerated() {
            let tid = try tagIDLocked(name: tag)
            guard let ins = try prepare("INSERT OR IGNORE INTO prompt_tags(prompt_id, tag_id, position) VALUES(?, ?, ?);") else { continue }
            bindText(ins, 1, prompt.id.uuidString)
            sqlite3_bind_int64(ins, 2, tid)
            bindInt(ins, 3, pos)
            if sqlite3_step(ins) != SQLITE_DONE { sqlite3_finalize(ins); throw Self.makeError("标签更新失败") }
            sqlite3_finalize(ins)
        }
    }

    private func cleanupOrphanTagsLocked() throws {
        try exec("DELETE FROM tags WHERE id NOT IN (SELECT tag_id FROM prompt_tags);")
    }

    private func insertCategoryLocked(_ c: PromptCategory) throws {
        guard let stmt = try prepare("INSERT INTO categories(id, name, name_norm, sort_order, created_at) VALUES(?, ?, ?, ?, ?);") else { throw Self.makeError("分类写入失败") }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, c.id.uuidString)
        bindText(stmt, 2, c.name)
        bindText(stmt, 3, Self.nameNorm(c.name))
        bindInt(stmt, 4, c.sortOrder)
        bindDouble(stmt, 5, c.createdAt.timeIntervalSince1970)
        if sqlite3_step(stmt) != SQLITE_DONE { throw Self.makeError("分类写入失败：\(String(cString: sqlite3_errmsg(db!)))") }
    }

    private func insertPromptLocked(_ p: Prompt) throws {
        guard let stmt = try prepare("INSERT INTO prompts(id, title, description, body, category_id, pinned, created_at, updated_at, last_used_at, use_count, is_example) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);") else { throw Self.makeError("Prompt 写入失败") }
        bindText(stmt, 1, p.id.uuidString)
        bindText(stmt, 2, p.title)
        bindText(stmt, 3, p.description)
        bindText(stmt, 4, p.body)
        bindNullableText(stmt, 5, p.categoryID?.uuidString)
        bindInt(stmt, 6, p.pinned ? 1 : 0)
        bindDouble(stmt, 7, p.createdAt.timeIntervalSince1970)
        bindDouble(stmt, 8, p.updatedAt.timeIntervalSince1970)
        bindNullableDouble(stmt, 9, p.lastUsedAt?.timeIntervalSince1970)
        bindInt(stmt, 10, p.useCount)
        bindInt(stmt, 11, p.isExample ? 1 : 0)
        let rc = sqlite3_step(stmt)
        sqlite3_finalize(stmt)
        if rc != SQLITE_DONE { throw Self.makeError("Prompt 写入失败：\(String(cString: sqlite3_errmsg(db!)))") }
        try syncTagsLocked(prompt: p)
    }

    private func updatePromptLocked(_ p: Prompt) throws {
        guard let stmt = try prepare("UPDATE prompts SET title=?, description=?, body=?, category_id=?, pinned=?, created_at=?, updated_at=?, last_used_at=?, use_count=?, is_example=? WHERE id=?;") else { throw Self.makeError("Prompt 更新失败") }
        bindText(stmt, 1, p.title)
        bindText(stmt, 2, p.description)
        bindText(stmt, 3, p.body)
        bindNullableText(stmt, 4, p.categoryID?.uuidString)
        bindInt(stmt, 5, p.pinned ? 1 : 0)
        bindDouble(stmt, 6, p.createdAt.timeIntervalSince1970)
        bindDouble(stmt, 7, p.updatedAt.timeIntervalSince1970)
        bindNullableDouble(stmt, 8, p.lastUsedAt?.timeIntervalSince1970)
        bindInt(stmt, 9, p.useCount)
        bindInt(stmt, 10, p.isExample ? 1 : 0)
        bindText(stmt, 11, p.id.uuidString)
        let rc = sqlite3_step(stmt)
        sqlite3_finalize(stmt)
        if rc != SQLITE_DONE { throw Self.makeError("Prompt 更新失败：\(String(cString: sqlite3_errmsg(db!)))") }
        try syncTagsLocked(prompt: p)
        try cleanupOrphanTagsLocked()
    }

    private func metaGetLocked(_ key: String) -> String? {
        guard let stmt = (try? prepare("SELECT value FROM meta WHERE key = ?;")) ?? nil else { return nil }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, key)
        if sqlite3_step(stmt) == SQLITE_ROW { return columnText(stmt, 0) }
        return nil
    }
    private func metaSetLocked(_ key: String, _ value: String) throws {
        guard let stmt = try prepare("INSERT INTO meta(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value=excluded.value;") else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, key); bindText(stmt, 2, value)
        if sqlite3_step(stmt) != SQLITE_DONE { throw Self.makeError("本地标记写入失败") }
    }

    private func loadLocked() throws {
        var loadedCategories: [PromptCategory] = []
        if let stmt = try prepare("SELECT id, name, sort_order, created_at FROM categories ORDER BY sort_order ASC, created_at ASC;") {
            while sqlite3_step(stmt) == SQLITE_ROW {
                let idStr = columnText(stmt, 0)
                guard let uuid = UUID(uuidString: idStr) else { continue }
                loadedCategories.append(PromptCategory(id: uuid, name: columnText(stmt, 1), sortOrder: columnInt(stmt, 2), createdAt: Date(timeIntervalSince1970: columnDouble(stmt, 3))))
            }
            sqlite3_finalize(stmt)
        }
        var loadedPrompts: [Prompt] = []
        if let stmt = try prepare("SELECT id, title, description, body, category_id, pinned, created_at, updated_at, last_used_at, use_count, is_example FROM prompts ORDER BY created_at ASC;") {
            var rows: [(Prompt, [String])] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                let idStr = columnText(stmt, 0)
                guard let uuid = UUID(uuidString: idStr) else { continue }
                let catID = columnNullableText(stmt, 4).flatMap { UUID(uuidString: $0) }
                let p = Prompt(
                    id: uuid,
                    title: columnText(stmt, 1),
                    description: columnText(stmt, 2),
                    body: columnText(stmt, 3),
                    categoryID: catID,
                    tags: [],
                    pinned: columnInt(stmt, 5) != 0,
                    createdAt: Date(timeIntervalSince1970: columnDouble(stmt, 6)),
                    updatedAt: Date(timeIntervalSince1970: columnDouble(stmt, 7)),
                    lastUsedAt: columnNullableDouble(stmt, 8).map { Date(timeIntervalSince1970: $0) },
                    useCount: columnInt(stmt, 9),
                    isExample: columnInt(stmt, 10) != 0
                )
                rows.append((p, []))
            }
            sqlite3_finalize(stmt)
            // Tags per prompt preserving position.
            for (idx, row) in rows.enumerated() {
                var tags: [String] = []
                if let ts = try? prepare("SELECT t.name FROM prompt_tags pt JOIN tags t ON t.id = pt.tag_id WHERE pt.prompt_id = ? ORDER BY pt.position ASC;") {
                    bindText(ts, 1, row.0.id.uuidString)
                    while sqlite3_step(ts) == SQLITE_ROW { tags.append(columnText(ts, 0)) }
                    sqlite3_finalize(ts)
                }
                var p = row.0
                p.tags = tags
                loadedPrompts.append(p)
                _ = idx
            }
        }
        categories = loadedCategories
        prompts = loadedPrompts
    }

    private func rebuildIndexLocked() {
        searchIndex.rebuild(prompts: prompts, categories: categories)
    }

    private func categoryName(for id: UUID?) -> String? {
        guard let id else { return nil }
        return categories.first { $0.id == id }?.name
    }

    private func sanitizedPrompt(_ p: Prompt) -> Prompt {
        var copy = p
        copy.tags = Self.cleanTags(p.tags)
        if let cid = copy.categoryID, !categories.contains(where: { $0.id == cid }) {
            copy.categoryID = nil
        }
        return copy
    }

    // MARK: - Public API

    public func reload() throws {
        lock.lock(); defer { lock.unlock() }
        try loadLocked()
        rebuildIndexLocked()
    }

    public func seedExamplesIfNeeded() throws {
        lock.lock(); defer { lock.unlock() }
        if metaGetLocked(Self.seededMetaKey) != nil { return }
        if prompts.isEmpty {
            let now = Date()
            let examples = [
                Prompt(title: "工作周报", description: "把零散进展整理成中文周报，周五交差用", body: "你是一名项目助理。请把我本周的工作记录整理成一份简洁的中文周报。\n\n本周完成：{{本周完成}}\n下周计划：{{下周计划:推进需求评审并完成上线}}\n需要协调：{{需要协调}}", pinned: true, createdAt: now, updatedAt: now, isExample: true),
                Prompt(title: "小红书爆款标题", description: "按主题和受众写 10 个标题", body: "你是一名小红书运营。请围绕 {{主题}}，为 {{受众:刚工作 2 年的职场人}} 写 10 个爆款标题。\n每个不超过 20 字，并给 3 个备选方向。", createdAt: now, updatedAt: now, isExample: true),
                Prompt(title: "代码 Review", description: "按正确性、安全、可读性逐条审查改动", body: "请按以下顺序 Review 这段代码，指出风险并给修改建议：\n1. 正确性与边界条件\n2. 安全与性能风险\n3. 可读性与命名\n\n{{代码片段}}", createdAt: now, updatedAt: now, isExample: true),
            ]
            try withTransaction {
                for ex in examples { try insertPromptLocked(ex) }
                try metaSetLocked(Self.seededMetaKey, "1")
            }
            prompts.append(contentsOf: examples)
            rebuildIndexLocked()
        } else {
            try withTransaction { try metaSetLocked(Self.seededMetaKey, "1") }
        }
    }

    public func addPrompt(_ prompt: Prompt) throws {
        lock.lock(); defer { lock.unlock() }
        if prompts.contains(where: { $0.id == prompt.id }) {
            throw Self.makeError("已经有一条相同的 Prompt 了")
        }
        let clean = sanitizedPrompt(prompt)
        try withTransaction { try insertPromptLocked(clean) }
        prompts.append(clean)
        searchIndex.upsert(clean, categoryName: categoryName(for: clean.categoryID))
    }

    public func updatePrompt(_ prompt: Prompt) throws {
        lock.lock(); defer { lock.unlock() }
        guard let idx = prompts.firstIndex(where: { $0.id == prompt.id }) else {
            throw Self.makeError("这条 Prompt 不存在，可能已被删除")
        }
        let clean = sanitizedPrompt(prompt)
        try withTransaction { try updatePromptLocked(clean) }
        prompts[idx] = clean
        searchIndex.upsert(clean, categoryName: categoryName(for: clean.categoryID))
    }

    public func deletePrompt(id: UUID) throws {
        lock.lock(); defer { lock.unlock() }
        guard prompts.contains(where: { $0.id == id }) else {
            throw Self.makeError("这条 Prompt 不存在，可能已被删除")
        }
        try withTransaction {
            guard let stmt = try prepare("DELETE FROM prompts WHERE id = ?;") else { return }
            bindText(stmt, 1, id.uuidString)
            let rc = sqlite3_step(stmt)
            sqlite3_finalize(stmt)
            if rc != SQLITE_DONE { throw Self.makeError("删除失败") }
            try cleanupOrphanTagsLocked()
        }
        prompts.removeAll { $0.id == id }
        searchIndex.remove(id: id)
    }

    public func recordUse(id: UUID, at date: Date = Date()) throws {
        lock.lock(); defer { lock.unlock() }
        guard let idx = prompts.firstIndex(where: { $0.id == id }) else { return }
        try withTransaction {
            guard let stmt = try prepare("UPDATE prompts SET last_used_at = ?, use_count = use_count + 1 WHERE id = ?;") else { return }
            bindDouble(stmt, 1, date.timeIntervalSince1970)
            bindText(stmt, 2, id.uuidString)
            let rc = sqlite3_step(stmt)
            sqlite3_finalize(stmt)
            if rc != SQLITE_DONE { throw Self.makeError("记录使用次数失败") }
        }
        prompts[idx].lastUsedAt = date
        prompts[idx].useCount += 1
        searchIndex.upsert(prompts[idx], categoryName: categoryName(for: prompts[idx].categoryID))
    }

    public func addCategory(_ category: PromptCategory) throws {
        lock.lock(); defer { lock.unlock() }
        if categories.contains(where: { $0.id == category.id }) {
            throw Self.makeError("已经有同名分类了")
        }
        let norm = Self.nameNorm(category.name)
        if categories.contains(where: { Self.nameNorm($0.name) == norm }) {
            throw Self.makeError("已经有同名分类了")
        }
        try withTransaction { try insertCategoryLocked(category) }
        categories.append(category)
        categories.sort { $0.sortOrder < $1.sortOrder }
        searchIndex.setCategories(categories)
    }

    public func updateCategory(_ category: PromptCategory) throws {
        lock.lock(); defer { lock.unlock() }
        guard let idx = categories.firstIndex(where: { $0.id == category.id }) else {
            throw Self.makeError("这个分类不存在，可能已被删除")
        }
        let norm = Self.nameNorm(category.name)
        if categories.contains(where: { $0.id != category.id && Self.nameNorm($0.name) == norm }) {
            throw Self.makeError("已经有同名分类了")
        }
        try withTransaction {
            guard let stmt = try prepare("UPDATE categories SET name=?, name_norm=?, sort_order=?, created_at=? WHERE id=?;") else { return }
            bindText(stmt, 1, category.name)
            bindText(stmt, 2, norm)
            bindInt(stmt, 3, category.sortOrder)
            bindDouble(stmt, 4, category.createdAt.timeIntervalSince1970)
            bindText(stmt, 5, category.id.uuidString)
            let rc = sqlite3_step(stmt)
            sqlite3_finalize(stmt)
            if rc != SQLITE_DONE { throw Self.makeError("分类更新失败：\(String(cString: sqlite3_errmsg(db!)))") }
        }
        categories[idx] = category
        searchIndex.setCategories(categories)
    }

    public func deleteCategory(id: UUID) throws {
        lock.lock(); defer { lock.unlock() }
        guard categories.contains(where: { $0.id == id }) else {
            throw Self.makeError("这个分类不存在，可能已被删除")
        }
        try withTransaction {
            guard let stmt = try prepare("UPDATE prompts SET category_id = NULL WHERE category_id = ?;") else { return }
            bindText(stmt, 1, id.uuidString)
            _ = sqlite3_step(stmt)
            sqlite3_finalize(stmt)
            guard let stmt2 = try prepare("DELETE FROM categories WHERE id = ?;") else { return }
            bindText(stmt2, 1, id.uuidString)
            _ = sqlite3_step(stmt2)
            sqlite3_finalize(stmt2)
        }
        categories.removeAll { $0.id == id }
        for idx in prompts.indices where prompts[idx].categoryID == id {
            prompts[idx].categoryID = nil
            searchIndex.upsert(prompts[idx], categoryName: nil)
        }
        searchIndex.setCategories(categories)
    }

    public func reorderCategories(_ orderedIDs: [UUID]) throws {
        lock.lock(); defer { lock.unlock() }
        // Ordered ids first in given order; remaining keep previous relative order after them.
        var ordered: [PromptCategory] = []
        var seen = Set<UUID>()
        for id in orderedIDs {
            if let c = categories.first(where: { $0.id == id }), seen.insert(id).inserted {
                var copy = c; copy.sortOrder = ordered.count; ordered.append(copy)
            }
        }
        for c in categories where !seen.contains(c.id) {
            var copy = c; copy.sortOrder = ordered.count; ordered.append(copy)
        }
        try withTransaction {
            for c in ordered {
                guard let stmt = try prepare("UPDATE categories SET sort_order = ? WHERE id = ?;") else { continue }
                bindInt(stmt, 1, c.sortOrder)
                bindText(stmt, 2, c.id.uuidString)
                _ = sqlite3_step(stmt)
                sqlite3_finalize(stmt)
            }
        }
        categories = ordered
        searchIndex.setCategories(categories)
    }

    public func replaceAll(prompts newPrompts: [Prompt], categories newCategories: [PromptCategory]) throws {
        lock.lock(); defer { lock.unlock() }
        // Dedup categories by id and norm name.
        var seenCatID = Set<UUID>(); var seenNorm = Set<String>(); var cats: [PromptCategory] = []
        for c in newCategories {
            let norm = Self.nameNorm(c.name)
            guard seenCatID.insert(c.id).inserted, seenNorm.insert(norm).inserted else { continue }
            cats.append(c)
        }
        let catIDs = Set(cats.map(\.id))
        var seenPID = Set<UUID>(); var ps: [Prompt] = []
        for p in newPrompts {
            guard seenPID.insert(p.id).inserted else { continue }
            var copy = p
            copy.tags = Self.cleanTags(p.tags)
            if let cid = copy.categoryID, !catIDs.contains(cid) { copy.categoryID = nil }
            ps.append(copy)
        }
        try withTransaction {
            try exec("DELETE FROM prompt_tags; DELETE FROM prompts; DELETE FROM tags; DELETE FROM categories;")
            for c in cats { try insertCategoryLocked(c) }
            for p in ps { try insertPromptLocked(p) }
        }
        categories = cats.sorted { $0.sortOrder < $1.sortOrder }
        prompts = ps
        rebuildIndexLocked()
    }

    public func prompt(id: UUID) -> Prompt? {
        lock.lock(); defer { lock.unlock() }
        return prompts.first { $0.id == id }
    }

    public func search(_ rawQuery: String) -> [SearchHit] {
        searchIndex.search(rawQuery)
    }

    // MARK: - Export

    private struct ExportPrompt: Codable {
        var id: String
        var title: String
        var description: String
        var body: String
        var categoryId: String?
        var tags: [String]
        var pinned: Bool
        var createdAt: String
        var updatedAt: String
        var lastUsedAt: String?
        var useCount: Int

        enum CodingKeys: String, CodingKey {
            case id, title, description, body, categoryId, tags, pinned, createdAt, updatedAt, lastUsedAt, useCount
        }

        // Always emit categoryId / lastUsedAt keys (null when nil), per export format in 03 §10.
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(id, forKey: .id)
            try c.encode(title, forKey: .title)
            try c.encode(description, forKey: .description)
            try c.encode(body, forKey: .body)
            if let categoryId { try c.encode(categoryId, forKey: .categoryId) } else { try c.encodeNil(forKey: .categoryId) }
            try c.encode(tags, forKey: .tags)
            try c.encode(pinned, forKey: .pinned)
            try c.encode(createdAt, forKey: .createdAt)
            try c.encode(updatedAt, forKey: .updatedAt)
            if let lastUsedAt { try c.encode(lastUsedAt, forKey: .lastUsedAt) } else { try c.encodeNil(forKey: .lastUsedAt) }
            try c.encode(useCount, forKey: .useCount)
        }
    }
    private struct ExportCategory: Codable {
        var id: String
        var name: String
        var sortOrder: Int
        var createdAt: String
    }
    private struct ExportBundle: Codable {
        var version: Int
        var exportedAt: String
        var appVersion: String
        var categories: [ExportCategory]
        var prompts: [ExportPrompt]
    }

    static let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    static func isoString(_ date: Date) -> String { isoFormatter.string(from: date) }
    static func parseISO(_ string: String) -> Date? {
        if let d = isoFormatter.date(from: string) { return d }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: string)
    }

    public func exportData() throws -> Data {
        lock.lock(); defer { lock.unlock() }
        let bundle = ExportBundle(
            version: 1,
            exportedAt: Self.isoString(Date()),
            appVersion: "1.0.0",
            categories: categories.sorted { $0.sortOrder < $1.sortOrder }.map {
                ExportCategory(id: $0.id.uuidString, name: $0.name, sortOrder: $0.sortOrder, createdAt: Self.isoString($0.createdAt))
            },
            prompts: prompts.filter { !$0.isExample }.map { p in
                ExportPrompt(
                    id: p.id.uuidString, title: p.title, description: p.description, body: p.body,
                    categoryId: p.categoryID?.uuidString, tags: p.tags, pinned: p.pinned,
                    createdAt: Self.isoString(p.createdAt), updatedAt: Self.isoString(p.updatedAt),
                    lastUsedAt: p.lastUsedAt.map { Self.isoString($0) }, useCount: p.useCount
                )
            }
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(bundle)
    }

    // MARK: - Import

    private struct PreparedCategory {
        var id: UUID
        var name: String
        var sortOrder: Int
        var createdAt: Date
    }
    private struct PreparedPrompt {
        var id: UUID
        var title: String
        var description: String
        var body: String
        var rawCategoryID: UUID?
        var tags: [String]
        var pinned: Bool
        var createdAt: Date
        var updatedAt: Date
        var lastUsedAt: Date?
        var useCount: Int
    }

    private func parseImport(data: Data) throws -> (categories: [PreparedCategory], prompts: [PreparedPrompt], skipped: Int, rawPromptCount: Int, catIDMap: [UUID: UUID]) {
        if data.count > 10 * 1024 * 1024 {
            throw Self.makeError("这个文件太大了（超过 10MB），无法导入")
        }
        let rootObj: Any
        do {
            rootObj = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw Self.makeError("这个文件不是有效的 JSON，无法导入")
        }
        guard let root = rootObj as? [String: Any] else {
            throw Self.makeError("导入文件的格式不对，无法导入")
        }
        guard let versionValue = root["version"] else {
            throw Self.makeError("导入文件缺少版本号，无法确认格式")
        }
        let version: Int
        if let n = versionValue as? NSNumber { version = n.intValue }
        else if let i = versionValue as? Int { version = i }
        else { throw Self.makeError("导入文件的版本号不对，无法导入") }
        if version > 1 {
            throw Self.makeError("这个文件是较新版本的格式（版本 \(version)），请先升级 PromptPick 后再导入")
        }
        if version < 1 {
            throw Self.makeError("导入文件的版本号不对，无法导入")
        }

        let rawCategories = (root["categories"] as? [Any]) ?? []
        if root["categories"] != nil && root["categories"] as? [Any] == nil {
            throw Self.makeError("导入文件里的分类格式不对")
        }
        let rawPrompts = (root["prompts"] as? [Any]) ?? []
        if root["prompts"] != nil && root["prompts"] as? [Any] == nil {
            throw Self.makeError("导入文件里的 Prompt 格式不对")
        }
        if rawCategories.count > 200 {
            throw Self.makeError("分类太多了（最多 200 个），无法导入")
        }
        if rawPrompts.count > 5000 {
            throw Self.makeError("Prompt 太多了（最多 5000 条），无法导入")
        }

        // Categories: dedup by id (first) and by norm name (first), record dup-id -> kept-id mapping.
        var catIDMap: [UUID: UUID] = [:]
        var preparedCats: [PreparedCategory] = []
        var seenCatIDs = Set<UUID>()
        var seenCatNorms: [String: UUID] = [:]
        for (idx, item) in rawCategories.enumerated() {
            guard let dict = item as? [String: Any],
                  let nameRaw = dict["name"] as? String else { continue }
            let name = nameRaw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { continue }
            let norm = Self.nameNorm(name)
            let parsedID = (dict["id"] as? String).flatMap { UUID(uuidString: $0) } ?? UUID()
            if let kept = seenCatNorms[norm] {
                catIDMap[parsedID] = kept
                continue
            }
            if seenCatIDs.contains(parsedID) {
                // Same id but different name: generate new id for this subsequent category; prompts referencing it now ambiguous - map dup to first kept (already).
                let newID = UUID()
                if let firstID = preparedCats.first(where: { $0.id == parsedID })?.id {
                    catIDMap[parsedID] = firstID
                    _ = newID
                }
                continue
            }
            seenCatIDs.insert(parsedID)
            seenCatNorms[norm] = parsedID
            var sortOrder = idx
            if let n = dict["sortOrder"] as? NSNumber { sortOrder = n.intValue }
            else if let i = dict["sortOrder"] as? Int { sortOrder = i }
            var created = Date()
            if let s = dict["createdAt"] as? String, let d = Self.parseISO(s) { created = d }
            preparedCats.append(PreparedCategory(id: parsedID, name: name, sortOrder: sortOrder, createdAt: created))
        }

        var skipped = 0
        var preparedPrompts: [PreparedPrompt] = []
        var seenPromptIDs = Set<UUID>()
        let now = Date()
        for item in rawPrompts {
            guard let dict = item as? [String: Any] else { skipped += 1; continue }
            let title = (dict["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let body = (dict["body"] as? String) ?? ""
            guard !title.isEmpty, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                skipped += 1
                continue
            }
            var pid = (dict["id"] as? String).flatMap { UUID(uuidString: $0) } ?? UUID()
            if seenPromptIDs.contains(pid) {
                pid = UUID()
            }
            seenPromptIDs.insert(pid)

            let description = (dict["description"] as? String) ?? ""
            var rawCat: UUID? = nil
            if let s = dict["categoryId"] as? String {
                rawCat = UUID(uuidString: s)
            } else if let s = dict["categoryID"] as? String {
                rawCat = UUID(uuidString: s)
            }
            if let rc = rawCat, let mapped = catIDMap[rc] {
                rawCat = mapped
            }
            var tags: [String] = []
            if let arr = dict["tags"] as? [Any] {
                tags = Self.cleanTags(arr.compactMap { $0 as? String })
            }
            var pinned = false
            if let b = dict["pinned"] as? Bool { pinned = b }
            else if let n = dict["pinned"] as? NSNumber { pinned = n.boolValue }
            var created = now
            if let s = dict["createdAt"] as? String, let d = Self.parseISO(s) { created = d }
            var updated = created
            if let s = dict["updatedAt"] as? String, let d = Self.parseISO(s) { updated = d }
            var lastUsed: Date? = nil
            if let s = dict["lastUsedAt"] as? String, let d = Self.parseISO(s) { lastUsed = d }
            var useCount = 0
            if let n = dict["useCount"] as? NSNumber { useCount = max(0, n.intValue) }
            else if let i = dict["useCount"] as? Int { useCount = max(0, i) }

            preparedPrompts.append(PreparedPrompt(id: pid, title: title, description: description, body: body, rawCategoryID: rawCat, tags: tags, pinned: pinned, createdAt: created, updatedAt: updated, lastUsedAt: lastUsed, useCount: useCount))
        }
        return (preparedCats, preparedPrompts, skipped, rawPrompts.count, catIDMap)
    }

    private func makePrompt(from prepared: PreparedPrompt, categoryID: UUID?) -> Prompt {
        Prompt(id: prepared.id, title: prepared.title, description: prepared.description, body: prepared.body, categoryID: categoryID, tags: prepared.tags, pinned: prepared.pinned, createdAt: prepared.createdAt, updatedAt: prepared.updatedAt, lastUsedAt: prepared.lastUsedAt, useCount: prepared.useCount, isExample: false)
    }

    static func promptsEquivalent(_ a: Prompt, _ b: Prompt) -> Bool {
        a.title == b.title
            && a.description == b.description
            && a.body == b.body
            && a.categoryID == b.categoryID
            && a.pinned == b.pinned
            && a.tags.map { $0.lowercased() } == b.tags.map { $0.lowercased() }
    }

    public func importData(_ data: Data, mode: ImportMode) throws -> ImportReport {
        // Parse & validate before touching DB.
        let parsed = try parseImport(data: data)

        lock.lock(); defer { lock.unlock() }

        // All invalid (and there was at least one prompt entry): do not modify DB.
        if parsed.rawPromptCount > 0 && parsed.prompts.isEmpty {
            let msg = "导入文件里没有可用的 Prompt，已跳过 \(parsed.skipped) 条，现有数据未改动。"
            return ImportReport(imported: 0, skipped: parsed.skipped, conflicts: [], message: msg)
        }

        switch mode {
        case .overwrite:
            let catIDs = Set(parsed.categories.map(\.id))
            let finalPrompts = parsed.prompts.map { pp -> Prompt in
                let cid = pp.rawCategoryID.flatMap { catIDs.contains($0) ? $0 : nil }
                return makePrompt(from: pp, categoryID: cid)
            }
            let finalCats = parsed.categories.map { PromptCategory(id: $0.id, name: $0.name, sortOrder: $0.sortOrder, createdAt: $0.createdAt) }
            try withTransaction {
                try exec("DELETE FROM prompt_tags; DELETE FROM prompts; DELETE FROM tags; DELETE FROM categories;")
                for c in finalCats { try insertCategoryLocked(c) }
                for p in finalPrompts { try insertPromptLocked(p) }
            }
            categories = finalCats.sorted { $0.sortOrder < $1.sortOrder }
            prompts = finalPrompts
            rebuildIndexLocked()
            let imported = finalPrompts.count
            let message = "已导入 \(imported) 条，跳过 \(parsed.skipped) 条，无冲突。"
            return ImportReport(imported: imported, skipped: parsed.skipped, conflicts: [], message: message)

        case .merge:
            var conflicts: [String] = []
            var imported = 0
            var skipped = parsed.skipped
            // Work on copies inside transaction; only publish to memory after commit.
            var workingCategories = categories
            var workingPrompts = prompts
            var importedPromptsToInsert: [Prompt] = []
            var newCategoriesToInsert: [PromptCategory] = []

            try withTransaction {
                // Categories first (in transaction).
                var idMap: [UUID: UUID] = [:] // file cat id -> local id
                var maxOrder = (workingCategories.map(\.sortOrder).max() ?? -1) + 1
                for pc in parsed.categories {
                    let norm = Self.nameNorm(pc.name)
                    if let existing = workingCategories.first(where: { Self.nameNorm($0.name) == norm }) {
                        idMap[pc.id] = existing.id
                    } else if workingCategories.contains(where: { $0.id == pc.id }) {
                        let newID = UUID()
                        let nc = PromptCategory(id: newID, name: pc.name, sortOrder: maxOrder, createdAt: pc.createdAt)
                        maxOrder += 1
                        try insertCategoryLocked(nc)
                        workingCategories.append(nc)
                        newCategoriesToInsert.append(nc)
                        idMap[pc.id] = newID
                    } else {
                        let nc = PromptCategory(id: pc.id, name: pc.name, sortOrder: maxOrder, createdAt: pc.createdAt)
                        maxOrder += 1
                        try insertCategoryLocked(nc)
                        workingCategories.append(nc)
                        newCategoriesToInsert.append(nc)
                        idMap[pc.id] = pc.id
                    }
                }

                for pp in parsed.prompts {
                    let mappedCatID: UUID? = pp.rawCategoryID.flatMap { idMap[$0] }
                    // If raw category id refers to a category that was deduped, parse stage already mapped; if unknown, idMap nil -> nil.
                    let candidate = makePrompt(from: pp, categoryID: mappedCatID)
                    if let existing = workingPrompts.first(where: { $0.id == candidate.id }) {
                        if Self.promptsEquivalent(existing, candidate) {
                            skipped += 1
                        } else {
                            conflicts.append(existing.title.isEmpty ? candidate.title : existing.title)
                        }
                        continue
                    }
                    try insertPromptLocked(candidate)
                    workingPrompts.append(candidate)
                    importedPromptsToInsert.append(candidate)
                    imported += 1
                }
                _ = newCategoriesToInsert; _ = importedPromptsToInsert
                try cleanupOrphanTagsLocked()
            }
            categories = workingCategories.sorted { $0.sortOrder < $1.sortOrder }
            prompts = workingPrompts
            rebuildIndexLocked()
            let conflictPart = conflicts.isEmpty ? "，无冲突。" : "，冲突 \(conflicts.count) 条已保留本机版本。"
            let message = "已导入 \(imported) 条，跳过 \(skipped) 条\(conflictPart)"
            return ImportReport(imported: imported, skipped: skipped, conflicts: conflicts, message: message)
        }
    }
}

private let SQLITE_TRANSIENT: sqlite3_destructor_type = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
