#if DEBUG
import Foundation
@testable import PromptPickCore

var failures = 0
func check(_ condition: Bool, _ message: String) {
    if !condition {
        failures += 1
        print("FAIL: \(message)")
    }
}
func checkThrows(_ message: String, _ block: () throws -> Void) {
    do {
        try block()
        check(false, message + " (expected throw)")
    } catch {
        _ = error
    }
}
func tempDir(_ label: String) -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("PromptPickTests-\(label)-\(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
func stringify(_ data: Data) -> String { String(data: data, encoding: .utf8) ?? "" }

// MARK: - VariableParser

check(VariableParser.variables(in: "{{a}}") == [PromptVariable(name: "a", defaultValue: "")], "var basic")
check(VariableParser.variables(in: "{{a:def}}") == [PromptVariable(name: "a", defaultValue: "def")], "var default")
check(VariableParser.variables(in: "{{  a  :  hi  }}") == [PromptVariable(name: "a", defaultValue: "hi")], "var trim name/default")
check(VariableParser.variables(in: "{{主题:你好}}").first?.name == "主题", "var chinese name")
check(VariableParser.variables(in: "{{my-var_1}}").first?.name == "my-var_1", "var hyphen underscore digit")
check(VariableParser.variables(in: "{{a:x:y:z}}").first?.defaultValue == "x:y:z", "var default with colons")
check(VariableParser.variables(in: "{{a:第一行\n第二行}}").first?.defaultValue == "第一行\n第二行", "var default newline chinese")
check(VariableParser.variables(in: "{{a:}}") == [PromptVariable(name: "a", defaultValue: "")], "var empty default valid")
check(VariableParser.variables(in: "{{}}").isEmpty, "var empty invalid")
check(VariableParser.variables(in: "{{   }}").isEmpty, "var blank invalid")
check(VariableParser.variables(in: "{{a b}}").isEmpty, "var space in name invalid")
check(VariableParser.variables(in: "{{:x}}").isEmpty, "var empty name invalid")
check(VariableParser.variables(in: "abc {{未闭合").isEmpty, "var unclosed none")
check(VariableParser.render("abc {{未闭合", values: [:]) == "abc {{未闭合", "var unclosed render literal")
check(VariableParser.render("{{a b}}", values: ["a": "X"]) == "{{a b}}", "var invalid render literal")
check(VariableParser.render("{{}}", values: [:]) == "{{}}", "var empty render literal")
check(VariableParser.variables(in: #"{{a{{b}}}}"#) == [PromptVariable(name: "b", defaultValue: "")], "var nested outer invalid inner valid")
check(VariableParser.render(#"{{a{{b}}}}"#, values: ["b": "X"]) == "{{aX}}", "var nested render")
check(VariableParser.variables(in: #"\{{主题}}"#).isEmpty, "var escaped not a variable")
check(VariableParser.render(#"\{{主题}}"#, values: ["主题": "X"]) == "{{主题}}", "var escaped render literal")
check(VariableParser.render(#"a\nb {{x}}"#, values: ["x": "1"]) == #"a\nb 1"#, "var other backslash literal")
check(VariableParser.variables(in: "{{a:1}}{{a:2}}{{b}}") == [PromptVariable(name: "a", defaultValue: "1"), PromptVariable(name: "b", defaultValue: "")], "var dedup first default wins")
check(VariableParser.render("{{a:def}}", values: ["a": ""]) == "", "render provided empty overrides default")
check(VariableParser.render("{{a:def}}", values: [:]) == "def", "render uses default when missing")
check(VariableParser.render("{{a}}", values: [:]) == "", "render no default empty")
check(VariableParser.render("{{a}}", values: ["a": "{{b}}"]) == "{{b}}", "render no recursion")
check(VariableParser.render("{{a}}{{b}}", values: ["a": "1", "b": "2"]) == "12", "render adjacent")
check(VariableParser.render("prefix {{ a }} suffix", values: ["a": "X"]) == "prefix X suffix", "render trimmed name")
check(VariableParser.variables(in: "{{a}}{{b:2}}{{a:9}}").map(\.name) == ["a", "b"], "var order first appearance")

do {
    let chunk = "hello world this is a long text {{x:def}} and more text "
    let big = String(repeating: chunk, count: 2500) // >100k chars
    let start = Date()
    let rendered = VariableParser.render(big, values: ["x": "Y"])
    let elapsed = Date().timeIntervalSince(start)
    check(big.count >= 100000, "var big size \(big.count)")
    check(rendered.contains("Y") && !rendered.contains("{{x"), "var big render")
    check(elapsed < 2.0, "var big render fast elapsed=\(elapsed)")
    print("variable 100k render seconds: \(elapsed)")
}

// MARK: - SearchIndex

func makePrompt(_ title: String, desc: String = "", body: String = "", tags: [String] = [], cat: UUID? = nil, pinned: Bool = false, useCount: Int = 0, lastUsedAt: Date? = nil, updatedAt: Date = Date()) -> Prompt {
    Prompt(title: title, description: desc, body: body, categoryID: cat, tags: tags, pinned: pinned, createdAt: Date(), updatedAt: updatedAt, lastUsedAt: lastUsedAt, useCount: useCount)
}

do {
    let idx = SearchIndex()
    let pTitle = makePrompt("周报模板", body: "无关内容")
    let pBody = makePrompt("别的标题", body: "这里有周报二字")
    idx.rebuild(prompts: [pBody, pTitle], categories: [])
    check(idx.search("").isEmpty, "search empty query []")
    check(idx.search("   ").isEmpty, "search blank query []")
    let hits = idx.search("周报")
    check(hits.first?.prompt.id == pTitle.id, "search title outweighs body")
    check(hits.contains { $0.prompt.id == pBody.id && $0.matchedFields.contains(.body) }, "search body matched field")
    check(hits.first?.matchedFields.contains(.title) == true, "search title matched field")
}

do {
    let idx = SearchIndex()
    let pTag = makePrompt("甲标题", tags: ["写作"])
    let pDesc = makePrompt("乙标题", desc: "写作技巧分享")
    idx.rebuild(prompts: [pDesc, pTag], categories: [])
    let hits = idx.search("写作")
    check(hits.first?.prompt.id == pTag.id, "search tag outweighs description")
}

do {
    let catWriting = PromptCategory(name: "写作")
    let catWork = PromptCategory(name: "工作")
    let p1 = makePrompt("周报一", tags: ["中文"], cat: catWriting.id)
    let p2 = makePrompt("周报二", tags: ["英文"], cat: catWriting.id)
    let p3 = makePrompt("周报三", tags: ["中文"], cat: catWork.id)
    let idx = SearchIndex()
    idx.rebuild(prompts: [p1, p2, p3], categories: [catWriting, catWork])
    check(Set(idx.search("#中文").map(\.prompt.id)) == [p1.id, p3.id], "search #tag filter")
    check(Set(idx.search("@写作").map(\.prompt.id)) == [p1.id, p2.id], "search @cat filter")
    check(idx.search("周报 #中文 @写作").map(\.prompt.id) == [p1.id], "search combined AND tag+cat+free")
    check(Set(idx.search("#中文 #英文").map(\.prompt.id)).isEmpty, "search multiple #tags AND none")
    check(idx.search("@不存在").isEmpty, "search unknown @cat empty")
}

do {
    let idx = SearchIndex()
    let both = makePrompt("周报", desc: "模板大全")
    let onlyOne = makePrompt("周报", desc: "别的")
    idx.rebuild(prompts: [both, onlyOne], categories: [])
    check(idx.search("周报 模板").map(\.prompt.id) == [both.id], "search multiword AND")
    check(idx.search("C#").isEmpty, "search C# on unrelated empty")
    let cs = makePrompt("C#编程指南")
    idx.rebuild(prompts: [cs], categories: [])
    check(idx.search("C#").map(\.prompt.id) == [cs.id], "search C# word-internal # as text")
    let mail = makePrompt("联系邮箱", body: "write to a@b.com please")
    idx.rebuild(prompts: [mail], categories: [])
    check(idx.search("a@b.com").map(\.prompt.id) == [mail.id], "search word-internal @ as text")
}

do {
    let idx = SearchIndex()
    let p = makePrompt("ＧＰＴ助手", desc: "Hello World")
    idx.rebuild(prompts: [p], categories: [])
    check(idx.search("gpt").map(\.prompt.id) == [p.id], "search fullwidth+case normalization")
    check(idx.search("GPT").map(\.prompt.id) == [p.id], "search uppercase")
    check(idx.search("hello").map(\.prompt.id) == [p.id], "search desc case-insensitive")
}

do {
    let idx = SearchIndex()
    let p = makePrompt("工作周报", desc: "每周总结")
    idx.rebuild(prompts: [p], categories: [])
    let full = idx.search("gongzuozhoubao")
    check(full.map(\.prompt.id) == [p.id] && full.first?.pinyinMatched == true, "pinyin full title")
    let initials = idx.search("gzzb")
    check(initials.map(\.prompt.id) == [p.id] && initials.first?.pinyinMatched == true, "pinyin initials title")
    check(idx.search("gongzuo").map(\.prompt.id) == [p.id], "pinyin partial full")
    let descHit = idx.search("meizh")
    check(descHit.map(\.prompt.id) == [p.id] && descHit.first?.pinyinMatched == true, "pinyin desc initials 每周")
    // Direct Chinese should outrank pinyin-only prompt.
    let q = makePrompt("gzzb 笔记")
    idx.rebuild(prompts: [p, q], categories: [])
    let ranked = idx.search("gzzb")
    check(ranked.first?.prompt.id == q.id, "direct latin outranks pinyin initials")
}

do {
    let idx = SearchIndex()
    let pinnedBody = makePrompt("普通标题", body: "命中词在这里", pinned: true)
    let titleHit = makePrompt("命中词标题")
    idx.rebuild(prompts: [titleHit, pinnedBody], categories: [])
    check(idx.search("命中词").first?.prompt.id == pinnedBody.id, "search pinned priority over score")
    check(idx.search("is:pinned").map(\.prompt.id) == [pinnedBody.id], "search is:pinned")
    let recent = makePrompt("近期条", lastUsedAt: Date())
    let stale = makePrompt("很久条", lastUsedAt: Date().addingTimeInterval(-90 * 24 * 3600))
    idx.rebuild(prompts: [recent, stale], categories: [])
    check(idx.search("is:recent").map(\.prompt.id) == [recent.id], "search is:recent")
}

do {
    // Perf: 5000 rebuild + searches (debug-build friendly loose bound)
    var prompts: [Prompt] = []
    prompts.reserveCapacity(5000)
    for i in 0..<5000 {
        prompts.append(makePrompt("标题\(i) 工作周报", desc: "描述第\(i)条内容 用于测试搜索", body: "正文第\(i)条，包含一些普通文本和关键词示例。", tags: ["标签\(i % 20)", "常用"], useCount: i % 15))
    }
    let idx = SearchIndex()
    let start = Date()
    idx.rebuild(prompts: prompts, categories: [])
    let rebuildElapsed = Date().timeIntervalSince(start)
    print("search rebuild seconds: \(rebuildElapsed)")
    var totalHits = 0
    for q in ["周报", "gongzuozhoubao", "gzzb", "标题123", "#常用", "正文999", "不存在的词xyz", "工作 常用"] {
        totalHits += idx.search(q).count
    }
    for i in 0..<50 {
        totalHits += idx.search("标题\(i)").count
    }
    let elapsed = Date().timeIntervalSince(start)
    print("search 5000 rebuild+58 searches seconds: \(elapsed) hits=\(totalHits)")
    check(elapsed < 10.0, "search perf loose bound elapsed=\(elapsed)")
    check(totalHits > 0, "search perf hits > 0")
}

// MARK: - Repository + SQLite

let repoRoot = tempDir("repo")
do {
    let dbURL = repoRoot.appendingPathComponent("nested/db.sqlite3")
    var repoOpt: PromptRepository? = try PromptRepository(databaseURL: dbURL)
    var repo = repoOpt!
    check(repo.prompts.isEmpty && repo.categories.isEmpty, "repo starts empty")

    try repo.seedExamplesIfNeeded()
    check(repo.prompts.count == 3 && repo.prompts.allSatisfy { $0.isExample }, "seed 3 examples")
    check(repo.prompts.contains { $0.title == "工作周报" && $0.variables.contains { $0.name == "本周完成" } }, "seed example variables")
    try repo.seedExamplesIfNeeded()
    check(repo.prompts.count == 3, "seed only once same instance")

    repoOpt = nil // close DB before reopen
    var repo2Opt: PromptRepository? = try PromptRepository(databaseURL: dbURL)
    var repo2 = repo2Opt!
    try repo2.seedExamplesIfNeeded()
    check(repo2.prompts.count == 3, "seed only once after reopen")

    // Category + prompt CRUD
    let cat = PromptCategory(name: "写作", sortOrder: 0)
    try repo2.addCategory(cat)
    checkThrows("duplicate category name throws") { try repo2.addCategory(PromptCategory(name: "写作")) }
    let p = Prompt(title: "润色句子", description: "把句子润色得通顺", body: "请润色：{{句子}}", categoryID: cat.id, tags: ["中文", "润色"], pinned: false)
    try repo2.addPrompt(p)
    check(repo2.prompt(id: p.id)?.title == "润色句子", "repo add+get prompt")
    check(repo2.search("润色句子").first?.prompt.id == p.id, "repo search after add")

    var updated = p
    updated.title = "润色句子改"
    updated.tags = ["润色", "中文"]
    try repo2.updatePrompt(updated)
    check(repo2.prompt(id: p.id)?.title == "润色句子改", "repo update prompt")
    check(repo2.prompt(id: p.id)?.tags == ["润色", "中文"], "repo tag order preserved on update")

    let useDate = Date()
    try repo2.recordUse(id: p.id, at: useDate)
    check(repo2.prompt(id: p.id)?.useCount == 1, "recordUse increments")
    check(repo2.prompt(id: p.id)?.lastUsedAt != nil, "recordUse sets lastUsedAt")

    checkThrows("update nonexistent prompt throws") { try repo2.updatePrompt(Prompt(title: "不存在", body: "x")) }
    checkThrows("delete nonexistent prompt throws") { try repo2.deletePrompt(id: UUID()) }

    // Persistence: reopen
    repo2Opt = nil
    var repo3Opt: PromptRepository? = try PromptRepository(databaseURL: dbURL)
    var repo3 = repo3Opt!
    check(repo3.prompt(id: p.id)?.title == "润色句子改", "repo persistence title after reopen")
    check(repo3.prompt(id: p.id)?.tags == ["润色", "中文"], "repo persistence tag order after reopen")
    check(repo3.prompt(id: p.id)?.useCount == 1, "repo persistence useCount after reopen")
    check(repo3.categories.contains { $0.id == cat.id }, "repo persistence category")

    // Rename category + search @ reflects new name
    var renamed = cat; renamed.name = "写作类"
    try repo3.updateCategory(renamed)
    check(repo3.search("@写作类").map(\.prompt.id).contains(p.id), "category rename reflected in search")
    check(repo3.search("@写作").isEmpty, "old category name no longer matches")

    // Delete category -> prompt uncategorized, not deleted
    try repo3.deleteCategory(id: cat.id)
    check(repo3.prompt(id: p.id) != nil && repo3.prompt(id: p.id)?.categoryID == nil, "delete category uncategories prompt")

    // Reorder categories
    let cA = PromptCategory(name: "甲类", sortOrder: 10)
    let cB = PromptCategory(name: "乙类", sortOrder: 11)
    let cC = PromptCategory(name: "丙类", sortOrder: 12)
    try repo3.addCategory(cA); try repo3.addCategory(cB); try repo3.addCategory(cC)
    try repo3.reorderCategories([cC.id, cA.id, cB.id])
    check(repo3.categories.map(\.id) == [cC.id, cA.id, cB.id], "reorder categories order")
    check(repo3.categories.map(\.sortOrder) == [0, 1, 2], "reorder categories sortOrder")

    // Delete prompt
    let victim = Prompt(title: "待删", body: "内容")
    try repo3.addPrompt(victim)
    try repo3.deletePrompt(id: victim.id)
    check(repo3.prompt(id: victim.id) == nil, "delete prompt")

    // Export structure: examples excluded, no isExample/apiKey/settings
    let exported = try repo3.exportData()
    let exportedStr = stringify(exported)
    check(!exportedStr.contains("isExample"), "export has no isExample field")
    check(!exportedStr.contains("apiKey"), "export has no apiKey")
    check(!exportedStr.contains("工作周报"), "export excludes example prompts")
    if let obj = try? JSONSerialization.jsonObject(with: exported) as? [String: Any] {
        check((obj["version"] as? Int) == 1, "export version 1")
        check(obj["exportedAt"] is String, "export exportedAt present")
        check(obj["categories"] is [Any], "export categories array")
        check(obj["prompts"] is [Any], "export prompts array")
        if let arr = obj["prompts"] as? [[String: Any]], let first = arr.first(where: { ($0["title"] as? String) == "润色句子改" }) {
            check(first["categoryId"] != nil, "export prompt has categoryId key")
            check(first["createdAt"] is String && first["updatedAt"] is String, "export prompt ISO dates")
            check(first["tags"] is [Any], "export prompt tags")
            check(first["isExample"] == nil, "export prompt no isExample key")
        } else {
            check(false, "export contains custom prompt")
        }
    } else {
        check(false, "export is valid JSON object")
    }

    // Overwrite round-trip into fresh repo
    let db2 = repoRoot.appendingPathComponent("second/db.sqlite3")
    let repoB = try PromptRepository(databaseURL: db2)
    let reportB = try repoB.importData(exported, mode: .overwrite)
    check(reportB.imported == repoB.prompts.count && reportB.imported > 0, "overwrite roundtrip imported count")
    check(repoB.prompt(id: p.id)?.title == "润色句子改", "overwrite roundtrip prompt preserved")
    check(repoB.prompt(id: p.id)?.tags == ["润色", "中文"], "overwrite roundtrip tags preserved")
    check(repoB.categories.map(\.name) == repo3.categories.map(\.name), "overwrite roundtrip categories")

    // Illegal files must not change DB
    let beforeIllegal = repoB.prompts.count
    checkThrows("garbage import throws") { _ = try repoB.importData(Data("not json".utf8), mode: .overwrite) }
    check(repoB.prompts.count == beforeIllegal, "garbage import leaves DB unchanged")
    let futureJSON = Data(#"{"version":99,"categories":[],"prompts":[]}"#.utf8)
    checkThrows("future version throws") { _ = try repoB.importData(futureJSON, mode: .overwrite) }
    check(repoB.prompts.count == beforeIllegal, "future version leaves DB unchanged")
    checkThrows("missing version throws") { _ = try repoB.importData(Data(#"{"prompts":[]}"#.utf8), mode: .merge) }

    // All-invalid prompts: no change
    let allBad = Data(#"{"version":1,"categories":[],"prompts":[{"title":"","body":"x"},{"title":"有标题但无正文","body":"   "}]}"#.utf8)
    let allBadReport = try repoB.importData(allBad, mode: .overwrite)
    check(allBadReport.imported == 0 && allBadReport.skipped == 2, "all-invalid import reports skipped")
    check(repoB.prompts.count == beforeIllegal, "all-invalid import leaves DB unchanged")

    // Partial invalid: valid imported, invalid skipped (overwrite)
    let partial = Data(#"{"version":1,"categories":[],"prompts":[{"title":"好的","body":"正文ok"},{"title":"","body":"x"}]}"#.utf8)
    let partialReport = try repoB.importData(partial, mode: .overwrite)
    check(partialReport.imported == 1 && partialReport.skipped == 1, "partial invalid skip counts")
    check(repoB.prompts.count == 1, "partial overwrite replaced content")

    // Too many categories rejected
    var manyCats = "{\"version\":1,\"categories\":["
    for i in 0..<201 { manyCats += "{\"id\":\"\(UUID().uuidString)\",\"name\":\"类\(i)\",\"sortOrder\":\(i)},"; }
    manyCats += "],\"prompts\":[]}"
    checkThrows("too many categories throws") { _ = try repoB.importData(Data(manyCats.utf8), mode: .overwrite) }
    check(repoB.prompts.count == 1, "too many categories leaves DB unchanged")

    repo3Opt = nil
    _ = repo
} catch {
    check(false, "repository section threw unexpectedly: \(error.localizedDescription)")
}

// Merge import
do {
    let dbURL = repoRoot.appendingPathComponent("merge/db.sqlite3")
    let repo = try PromptRepository(databaseURL: dbURL)
    let localCat = PromptCategory(name: "写作", sortOrder: 0)
    try repo.addCategory(localCat)
    let equivalent = Prompt(title: "等价条", description: "描述", body: "正文等价", categoryID: localCat.id, tags: ["中文"], pinned: false)
    let conflictLocal = Prompt(title: "周报润色", description: "描述", body: "本机版本正文", categoryID: localCat.id, tags: ["本机"], pinned: false)
    try repo.addPrompt(equivalent)
    try repo.addPrompt(conflictLocal)

    let fileCatWritingID = UUID()
    let fileCatNewID = UUID()
    let newPromptID = UUID()
    let unknownCatPromptID = UUID()
    let file: [String: Any] = [
        "version": 1,
        "exportedAt": "2026-12-16T10:30:00.000Z",
        "categories": [
            ["id": fileCatWritingID.uuidString, "name": "写作", "sortOrder": 0, "createdAt": "2026-12-01T08:00:00.000Z"],
            ["id": fileCatNewID.uuidString, "name": "新分类", "sortOrder": 1, "createdAt": "2026-12-01T08:00:00.000Z"],
        ],
        "prompts": [
            // equivalent -> skipped
            ["id": equivalent.id.uuidString, "title": "等价条", "description": "描述", "body": "正文等价", "categoryId": fileCatWritingID.uuidString, "tags": ["中文"], "pinned": false, "createdAt": "2026-12-01T08:00:00.000Z", "updatedAt": "2026-12-02T08:00:00.000Z", "lastUsedAt": NSNull(), "useCount": 0],
            // conflict -> keep local
            ["id": conflictLocal.id.uuidString, "title": "周报润色", "description": "描述", "body": "导入版本正文不同", "categoryId": fileCatWritingID.uuidString, "tags": ["导入"], "pinned": false, "createdAt": "2026-12-01T08:00:00.000Z", "updatedAt": "2026-12-02T08:00:00.000Z", "lastUsedAt": NSNull(), "useCount": 0],
            // new with new category -> imported
            ["id": newPromptID.uuidString, "title": "新条目", "description": "新建", "body": "新正文", "categoryId": fileCatNewID.uuidString, "tags": ["新"], "pinned": false, "createdAt": "2026-12-01T08:00:00.000Z", "updatedAt": "2026-12-01T08:00:00.000Z", "lastUsedAt": NSNull(), "useCount": 0],
            // new unknown category -> imported, category nil
            ["id": unknownCatPromptID.uuidString, "title": "无分类条", "description": "", "body": "正文无分类", "categoryId": UUID().uuidString, "tags": [], "pinned": false, "createdAt": "2026-12-01T08:00:00.000Z", "updatedAt": "2026-12-01T08:00:00.000Z", "lastUsedAt": NSNull(), "useCount": 0],
        ],
    ]
    let fileData = try JSONSerialization.data(withJSONObject: file)
    let report = try repo.importData(fileData, mode: .merge)
    check(report.imported == 2, "merge imported 2 got \(report.imported)")
    check(report.skipped == 1, "merge skipped equivalent 1 got \(report.skipped)")
    check(report.conflicts == ["周报润色"], "merge conflicts list got \(report.conflicts)")
    check(report.message.contains("已导入 2 条"), "merge message summary")
    check(repo.prompt(id: conflictLocal.id)?.body == "本机版本正文", "merge conflict keeps local body")
    check(repo.prompt(id: conflictLocal.id)?.tags == ["本机"], "merge conflict keeps local tags no marker tag")
    check(repo.prompt(id: newPromptID)?.categoryID != nil, "merge new prompt has category")
    check(repo.categories.first(where: { $0.name == "新分类" })?.id == repo.prompt(id: newPromptID)?.categoryID, "merge new category remapped")
    check(repo.prompt(id: unknownCatPromptID)?.categoryID == nil, "merge unknown category -> nil")

    // Idempotent second merge
    let countAfterFirst = repo.prompts.count
    let report2 = try repo.importData(fileData, mode: .merge)
    check(report2.imported == 0, "merge second time imported 0 got \(report2.imported)")
    check(repo.prompts.count == countAfterFirst, "merge idempotent count unchanged")
    check(report2.conflicts == ["周报润色"], "merge second time conflicts relisted")
    check(repo.prompt(id: conflictLocal.id)?.body == "本机版本正文", "merge second time local still kept")

    // replaceAll sanity
    let r1 = Prompt(title: "替换条", body: "替换正文")
    try repo.replaceAll(prompts: [r1], categories: [])
    check(repo.prompts.map(\.id) == [r1.id] && repo.categories.isEmpty, "replaceAll replaces content")
} catch {
    check(false, "merge section threw unexpectedly: \(error.localizedDescription)")
}

// Seed does not reseed when DB already has data but no marker (fresh DB with prompt added first)
do {
    let dbURL = repoRoot.appendingPathComponent("preseed/db.sqlite3")
    let repo = try PromptRepository(databaseURL: dbURL)
    try repo.addPrompt(Prompt(title: "已有条", body: "已有正文"))
    try repo.seedExamplesIfNeeded()
    check(repo.prompts.count == 1, "seed with existing data only writes marker, no examples")
    try repo.seedExamplesIfNeeded()
    check(repo.prompts.count == 1, "seed marker prevents later seeding")
} catch {
    check(false, "preseed section threw: \(error.localizedDescription)")
}

// MARK: - ConfigStore

do {
    let dir = tempDir("config")
    let suite = "PromptPickTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    let store = ConfigStore(defaults: defaults, appSupportDirectory: dir)
    check(store.config.ai.baseURL == "https://api.deepseek.com", "config default baseURL deepseek")
    check(store.config.ai.model == "deepseek-flash", "config default model")
    check(store.config.hotKeyKeyCode == 8 && store.config.hotKeyModifiers == 4096, "config default hotkey")

    var custom = AppConfig()
    custom.hotKeyKeyCode = 99
    custom.ai.model = "my-model"
    custom.onboardingCompleted = true
    store.config = custom
    let store2 = ConfigStore(defaults: defaults, appSupportDirectory: dir)
    check(store2.config.hotKeyKeyCode == 99 && store2.config.ai.model == "my-model" && store2.config.onboardingCompleted, "config roundtrip via UserDefaults")

    check(store.loadAPIKey() == "", "api key missing returns empty")
    store.saveAPIKey("secret-123")
    check(store.loadAPIKey() == "secret-123", "api key roundtrip")
    let keyURL = dir.appendingPathComponent("ai-config.json")
    var perms = -1
    if let attrs = try? FileManager.default.attributesOfItem(atPath: keyURL.path),
       let num = attrs[.posixPermissions] as? NSNumber { perms = num.intValue & 0o777 }
    check(perms == 0o600, "api key file 0600 got \(String(perms, radix: 8))")
    var dirPerms = -1
    if let attrs = try? FileManager.default.attributesOfItem(atPath: dir.path),
       let num = attrs[.posixPermissions] as? NSNumber { dirPerms = num.intValue & 0o777 }
    check(dirPerms == 0o700, "app support dir 0700 got \(String(dirPerms, radix: 8))")
    store.saveAPIKey("")
    check(store.loadAPIKey() == "" && FileManager.default.fileExists(atPath: keyURL.path), "api key empty save writes file")

    check(ConfigStore.defaultDatabaseURL.lastPathComponent == "promptpick.sqlite3", "defaultDatabaseURL filename")
    check(ConfigStore.defaultAppSupportDirectory.lastPathComponent == "PromptPick", "defaultAppSupportDirectory name")
    defaults.removePersistentDomain(forName: suite)
}

// MARK: - AIService

func aiBodyDict(_ request: URLRequest?) -> [String: Any]? {
    guard let body = request?.httpBody else { return nil }
    return try? JSONSerialization.jsonObject(with: body) as? [String: Any]
}
func aiMakeData(content: String) -> Data {
    let obj: [String: Any] = ["choices": [["message": ["content": content, "reasoning_content": "思考内容应忽略"]]]]
    return (try? JSONSerialization.data(withJSONObject: obj)) ?? Data()
}

do {
    check(AIService.endpointURL(baseURL: "https://api.deepseek.com")?.absoluteString == "https://api.deepseek.com/chat/completions", "endpoint appends path")
    check(AIService.endpointURL(baseURL: "https://api.deepseek.com/")?.absoluteString == "https://api.deepseek.com/chat/completions", "endpoint trims trailing slash")
    check(AIService.endpointURL(baseURL: "https://api.deepseek.com/v1/")?.absoluteString == "https://api.deepseek.com/v1/chat/completions", "endpoint v1")
    check(AIService.endpointURL(baseURL: "https://api.deepseek.com/chat/completions")?.absoluteString == "https://api.deepseek.com/chat/completions", "endpoint already full unchanged")
    check(AIService.endpointURL(baseURL: "  https://x.test/v1//  ")?.absoluteString == "https://x.test/v1/chat/completions", "endpoint trim spaces and slashes")

    let config = AIConfig()
    check(config.baseURL == "https://api.deepseek.com" && config.model == "deepseek-flash" && config.timeout == 15 && !config.includeBody, "AIConfig defaults deepseek")
    let samplePrompts = [makePrompt("周报", desc: "周报描述", body: "正文", tags: ["工作"])]
    let req = AIService.makeRecommendRequest(config: config, apiKey: "mykey", query: "写周报", prompts: samplePrompts, categories: [])
    let body = aiBodyDict(req)
    check(body?["model"] as? String == "deepseek-flash", "ai request model")
    check((body?["thinking"] as? [String: Any])?["type"] as? String == "disabled", "ai request thinking disabled")
    check((body?["response_format"] as? [String: Any])?["type"] as? String == "json_object", "ai request response_format")
    check((body?["stream"] as? Bool) == false, "ai request stream false")
    check(req?.httpMethod == "POST", "ai request POST")
    check(req?.value(forHTTPHeaderField: "Content-Type") == "application/json", "ai request content-type")
    check(req?.value(forHTTPHeaderField: "Authorization") == "Bearer mykey", "ai request auth header with key")
    let reqNoKey = AIService.makeRecommendRequest(config: config, apiKey: " ", query: "q", prompts: samplePrompts, categories: [])
    check(reqNoKey?.value(forHTTPHeaderField: "Authorization") == nil, "ai request no auth header empty key")
    if let msgs = body?["messages"] as? [[String: Any]] {
        check(msgs.count == 2 && (msgs.first?["role"] as? String) == "system", "ai request system+user messages")
        let userContent = (msgs.last?["content"] as? String) ?? ""
        check(userContent.contains("写周报"), "ai user message contains query")
        check(userContent.contains(samplePrompts[0].id.uuidString), "ai user message contains candidate id")
        check(!userContent.contains("正文"), "ai default excludes body")
    } else {
        check(false, "ai request messages present")
    }

    var bodyCfg = AIConfig(); bodyCfg.includeBody = true
    let longBody = String(repeating: "字", count: 500)
    let withBodyPrompt = makePrompt("长正文", body: longBody)
    let reqBody = AIService.makeRecommendRequest(config: bodyCfg, apiKey: "", query: "q", prompts: [withBodyPrompt], categories: [])
    let bodyStr = stringify(reqBody?.httpBody ?? Data())
    check(bodyStr.contains(String(repeating: "字", count: 400)), "ai includeBody includes 400 chars")
    check(!bodyStr.contains(String(repeating: "字", count: 401)), "ai includeBody truncates at 400")

    let testBody = AIService.makeTestRequestBody(config: config)
    check((testBody["thinking"] as? [String: Any])?["type"] as? String == "disabled", "testConnection body thinking disabled")

    // Candidate selection >200
    var many: [Prompt] = []
    for i in 0..<250 { many.append(makePrompt("无关标题\(i)", desc: "无关", body: "无关")) }
    for i in 0..<5 { many.append(makePrompt("周报相关\(i)", desc: "周报")) }
    // makePrompt pinned variant for filler check
    let pinnedFiller = Prompt(title: "置顶填充", description: "无关", body: "无关", pinned: true, updatedAt: Date())
    many.append(pinnedFiller)
    let selected = AIService.selectCandidates(query: "周报", prompts: many, categories: [], includeBody: false)
    check(selected.count == 40, "ai >200 candidates trimmed to 40 got \(selected.count)")
    check(selected.contains { $0.prompt.title.contains("周报相关") }, "ai >200 keeps relevant")
    check(selected.contains { $0.prompt.id == pinnedFiller.id }, "ai >200 pinned filler included")

    // Parsing
    let id1 = UUID(); let id2 = UUID(); let id3 = UUID(); let id4 = UUID()
    let valid: Set<UUID> = [id1, id2, id3, id4]
    do {
        let recs = try AIService.parseRecommendations(data: aiMakeData(content: "{\"results\":[{\"id\":\"\(id1.uuidString)\",\"reason\":\"合适\",\"confidence\":0.9}]}"), validIDs: valid)
        check(recs == [AIRec(promptID: id1, reason: "合适")], "ai parse plain json")
    } catch { check(false, "ai parse plain threw \(error)") }

    do {
        let fenced = "```json\n{\"results\":[{\"id\":\"\(id2.uuidString)\",\"reason\":\"好\"}]}\n```"
        let recs = try AIService.parseRecommendations(content: fenced, validIDs: valid)
        check(recs.first?.promptID == id2, "ai parse fenced json")
    } catch { check(false, "ai parse fenced threw \(error)") }

    do {
        let fake = UUID()
        let content = "前言 {\"results\":[{\"id\":\"\(fake.uuidString)\",\"reason\":\"编造\"},{\"id\":\"\(id1.uuidString)\",\"reason\":\"真\"}]} 后记"
        let recs = try AIService.parseRecommendations(content: content, validIDs: valid)
        check(recs.count == 1 && recs.first?.promptID == id1, "ai parse ignores fabricated id and extracts braces")
    } catch { check(false, "ai parse fabricated threw \(error)") }

    do {
        let longReason = String(repeating: "理", count: 100)
        let content = "{\"results\":[{\"id\":\"\(id1.uuidString)\",\"reason\":\"\(longReason)\"},{\"id\":\"\(id1.uuidString)\",\"reason\":\"dup\"},{\"id\":\"\(id2.uuidString)\",\"reason\":\"二\"},{\"id\":\"\(id3.uuidString)\",\"reason\":\"三\"},{\"id\":\"\(id4.uuidString)\",\"reason\":\"四\"}]}"
        let recs = try AIService.parseRecommendations(content: content, validIDs: valid)
        check(recs.count == 3, "ai parse dedup and cap 3 got \(recs.count)")
        check(recs.first?.reason.count == 60, "ai parse reason truncated 60 got \(recs.first?.reason.count ?? -1)")
        check(recs.map(\.promptID) == [id1, id2, id3], "ai parse order preserved")
    } catch { check(false, "ai parse dedup threw \(error)") }

    do {
        let recs = try AIService.parseRecommendations(content: "{\"results\":[]}", validIDs: valid)
        check(recs.isEmpty, "ai parse empty array valid")
    } catch { check(false, "ai parse empty threw \(error)") }

    do {
        _ = try AIService.parseRecommendations(content: "not json at all", validIDs: valid)
        check(false, "ai parse invalid should throw")
    } catch {
        check(true, "ai parse invalid throws")
    }

    // reasoning_content ignored: content parsed, reasoning not used (already embedded in aiMakeData)
    do {
        let recs = try AIService.parseRecommendations(data: aiMakeData(content: "{\"results\":[{\"id\":\"\(id3.uuidString)\",\"reason\":\"对\"}]}"), validIDs: valid)
        check(recs.first?.reason == "对", "ai ignores reasoning_content field")
    } catch { check(false, "ai reasoning threw \(error)") }
}

// Network error mapping via unreachable localhost (connection refused -> network/timeout AIServiceError, not crash)
do {
    let badConfig = AIConfig(baseURL: "http://127.0.0.1:9", model: "m", timeout: 2, includeBody: false)
    let service = AIService(config: badConfig)
    let sem = DispatchSemaphore(value: 0)
    var captured: Error?
    Task {
        do { try await service.testConnection(apiKey: "") } catch { captured = error }
        sem.signal()
    }
    _ = sem.wait(timeout: .now() + 15)
    check(captured != nil, "ai unreachable testConnection throws")
    if let err = captured as? AIServiceError {
        var mappedOK = false
        switch err {
        case .network, .timeout: mappedOK = true
        default: mappedOK = false
        }
        check(mappedOK, "ai network error mapped to AIServiceError.network/timeout got \(err)")
    } else {
        check(false, "ai network error type AIServiceError got \(captured as Any)")
    }
}

// Not configured throws without network
do {
    let sem = DispatchSemaphore(value: 0)
    var captured: Error?
    let service = AIService(config: AIConfig(baseURL: " ", model: "", timeout: 5))
    Task {
        do { _ = try await service.recommend(query: "q", prompts: [makePrompt("t", body: "b")], categories: [], apiKey: "") } catch { captured = error }
        sem.signal()
    }
    _ = sem.wait(timeout: .now() + 5)
    check((captured as? AIServiceError) == .notConfigured, "ai not configured when baseURL/model empty")
}

// Cleanup temp dirs
try? FileManager.default.removeItem(at: repoRoot)

if failures > 0 {
    print("\(failures) test(s) failed")
    exit(1)
}
print("ALL TESTS PASSED")
#else
// Release builds (build-app.sh release) also compile this target; @testable is debug-only.
print("Run tests in debug configuration: swift run PromptPickCoreTests")
#endif
