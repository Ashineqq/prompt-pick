import Foundation

public final class SearchIndex: @unchecked Sendable {
    private struct Entry {
        var prompt: Prompt
        var categoryName: String?
        var categoryNameNorm: String?
        var normTitle: String
        var normDescription: String
        var normBody: String
        var compactTitle: String
        var compactDescription: String
        var compactBody: String
        var normTags: [String]
        var titleFullPinyin: String
        var titleInitials: String
        var descFullPinyin: String
        var descInitials: String
    }

    private let lock = NSLock()
    private var entries: [Entry] = []
    private var categoryNames: [UUID: String] = [:]

    public init() {}

    // MARK: - Normalization & pinyin (internal static for tests)

    private static let foldingLocale = Locale(identifier: "en_US")

    static func normalize(_ text: String) -> String {
        // Fast path: lowercasing + fullwidth mapping manually, avoiding ICU folding
        // for the common CJK / ASCII case. Fall back to folding only when accented
        // Latin / combining marks are present (diacritic stripping needed).
        var needsFolding = false
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if (0x00C0...0x024F).contains(v) || (0x0300...0x036F).contains(v) || (0x1E00...0x1EFF).contains(v) {
                needsFolding = true
                break
            }
        }
        let folded: String
        if needsFolding {
            folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: foldingLocale)
        } else {
            var mapped = ""
            mapped.reserveCapacity(text.count)
            for scalar in text.lowercased().unicodeScalars {
                let v = scalar.value
                if (0xFF01...0xFF5E).contains(v), let s = UnicodeScalar(v - 0xFEE0) {
                    mapped.unicodeScalars.append(s)
                } else if v == 0x3000 {
                    mapped.append(" ")
                } else {
                    mapped.unicodeScalars.append(scalar)
                }
            }
            folded = mapped
        }
        // Collapse all whitespace runs to a single space and trim.
        var out = ""
        var lastWasSpace = true // trims leading
        for ch in folded {
            if ch.isWhitespace {
                if !lastWasSpace {
                    out.append(" ")
                    lastWasSpace = true
                }
            } else {
                out.append(ch)
                lastWasSpace = false
            }
        }
        if out.hasSuffix(" ") { out.removeLast() }
        return out
    }

    static func compact(_ normalized: String) -> String {
        normalized.filter { !$0.isWhitespace }
    }

    /// Returns (fullPinyin, initials) using CFStringTransform ToLatin + StripDiacritics.
    static func pinyinStrings(for text: String) -> (full: String, initials: String) {
        guard !text.isEmpty else { return ("", "") }
        let mutable = NSMutableString(string: text) as CFMutableString
        CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
        CFStringTransform(mutable, nil, kCFStringTransformStripDiacritics, false)
        let latin = (mutable as String).lowercased()
        // Split into letter-only syllables.
        var syllables: [String] = []
        var current = ""
        for ch in latin {
            if ch.isLetter, ch.isASCII {
                current.append(ch)
            } else {
                if !current.isEmpty { syllables.append(current); current = "" }
            }
        }
        if !current.isEmpty { syllables.append(current) }
        let full = syllables.joined()
        let initials = syllables.compactMap { $0.first }.map(String.init).joined()
        return (full, initials)
    }

    private func makeEntry(_ prompt: Prompt, categoryName: String?) -> Entry {
        let nt = Self.normalize(prompt.title)
        let nd = Self.normalize(prompt.description)
        let nb = Self.normalize(prompt.body)
        let tp = Self.pinyinStrings(for: prompt.title)
        let dp = Self.pinyinStrings(for: prompt.description)
        return Entry(
            prompt: prompt,
            categoryName: categoryName,
            categoryNameNorm: categoryName.map { Self.normalize($0) },
            normTitle: nt,
            normDescription: nd,
            normBody: nb,
            compactTitle: Self.compact(nt),
            compactDescription: Self.compact(nd),
            compactBody: Self.compact(nb),
            normTags: prompt.tags.map { Self.normalize($0) },
            titleFullPinyin: tp.full,
            titleInitials: tp.initials,
            descFullPinyin: dp.full,
            descInitials: dp.initials
        )
    }

    public func rebuild(prompts: [Prompt], categories: [PromptCategory]) {
        let cats = Dictionary(categories.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let built = prompts.map { makeEntry($0, categoryName: $0.categoryID.flatMap { cats[$0] }) }
        lock.lock(); defer { lock.unlock() }
        categoryNames = cats
        entries = built
    }

    /// Update category name mapping without recomputing pinyin. Refreshes entries pointing at those categories.
    public func setCategories(_ categories: [PromptCategory]) {
        lock.lock(); defer { lock.unlock() }
        categoryNames = Dictionary(categories.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        for idx in entries.indices {
            if let cid = entries[idx].prompt.categoryID {
                let name = categoryNames[cid]
                entries[idx].categoryName = name
                entries[idx].categoryNameNorm = name.map { Self.normalize($0) }
            } else {
                entries[idx].categoryName = nil
                entries[idx].categoryNameNorm = nil
            }
        }
    }

    public func upsert(_ prompt: Prompt, categoryName: String?) {
        lock.lock()
        let resolved: String?
        if let cid = prompt.categoryID {
            resolved = categoryName ?? categoryNames[cid]
            if let categoryName { categoryNames[cid] = categoryName }
        } else {
            resolved = nil
        }
        lock.unlock()
        let entry = makeEntry(prompt, categoryName: resolved)
        lock.lock(); defer { lock.unlock() }
        if let idx = entries.firstIndex(where: { $0.prompt.id == prompt.id }) {
            entries[idx] = entry
        } else {
            entries.append(entry)
        }
    }

    public func remove(id: UUID) {
        lock.lock(); defer { lock.unlock() }
        entries.removeAll { $0.prompt.id == id }
    }

    public func categoryName(for id: UUID?) -> String? {
        guard let id else { return nil }
        lock.lock(); defer { lock.unlock() }
        return categoryNames[id]
    }

    // MARK: - Scoring helpers

    private func fieldMultiplier(text: String, compactText: String, term: String) -> Double {
        if text.isEmpty { return 0 }
        if text == term { return 1.5 }
        if text.hasPrefix(term) { return 1.25 }
        if text.contains(term) { return 1.0 }
        if compactText.contains(term) { return 0.9 }
        return 0
    }

    private func pinyinMultiplier(full: String, initials: String, term: String) -> Double {
        guard !term.isEmpty, term.allSatisfy({ $0.isASCII && $0.isLetter }) else { return 0 }
        var best = 0.0
        if !full.isEmpty {
            if full == term { best = max(best, 0.8) }
            else if full.hasPrefix(term) { best = max(best, 0.65) }
            else if full.contains(term) { best = max(best, 0.55) }
        }
        if !initials.isEmpty {
            if initials == term { best = max(best, 0.45) }
            else if initials.hasPrefix(term) { best = max(best, 0.40) }
            else if initials.contains(term) { best = max(best, 0.36) }
        }
        return best
    }

    public func search(_ rawQuery: String) -> [SearchHit] {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        // Parse query tokens from raw (split on whitespace).
        let rawTokens = trimmed.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        var tagFilters: [String] = []
        var categoryFilters: [String] = []
        var requirePinned = false
        var requireRecent = false
        var freeTerms: [String] = []

        for token in rawTokens {
            if token.hasPrefix("#"), token.count > 1 {
                tagFilters.append(Self.normalize(String(token.dropFirst())))
            } else if token.hasPrefix("@"), token.count > 1 {
                categoryFilters.append(Self.normalize(String(token.dropFirst())))
            } else if token.lowercased() == "is:pinned" {
                requirePinned = true
            } else if token.lowercased() == "is:recent" {
                requireRecent = true
            } else {
                let nt = Self.normalize(token)
                if !nt.isEmpty { freeTerms.append(nt) }
            }
        }
        // Tokens that were only filters and no free terms still constitute a query.
        // A query of only bare "#" / "@" becomes a free term above (normalized "#" / "@").

        let now = Date()
        lock.lock()
        let snapshot = entries
        lock.unlock()

        var hits: [SearchHit] = []
        hits.reserveCapacity(snapshot.count)

        for entry in snapshot {
            let p = entry.prompt
            if requirePinned, !p.pinned { continue }
            if requireRecent {
                guard let used = p.lastUsedAt else { continue }
                guard now.timeIntervalSince(used) <= 30 * 24 * 3600 else { continue }
            }
            if !tagFilters.isEmpty {
                let tagSet = Set(entry.normTags)
                if !tagFilters.allSatisfy({ tagSet.contains($0) }) { continue }
            }
            if !categoryFilters.isEmpty {
                guard let cn = entry.categoryNameNorm else { continue }
                if !categoryFilters.allSatisfy({ $0 == cn }) { continue }
            }

            var matchedFields = Set<SearchField>()
            if !tagFilters.isEmpty { matchedFields.insert(.tag) }
            var pinyinMatched = false
            var total = 0.0
            var allTermsMatched = true

            for term in freeTerms {
                var termScore = 0.0
                var termMatched = false

                // Title: direct vs pinyin
                let titleDirect = fieldMultiplier(text: entry.normTitle, compactText: entry.compactTitle, term: term)
                let titlePy = pinyinMultiplier(full: entry.titleFullPinyin, initials: entry.titleInitials, term: term)
                let titleMult = max(titleDirect, titlePy)
                if titleMult > 0 {
                    termScore += 100 * titleMult
                    termMatched = true
                    matchedFields.insert(.title)
                    if titlePy > titleDirect { pinyinMatched = true }
                }

                // Description
                let descDirect = fieldMultiplier(text: entry.normDescription, compactText: entry.compactDescription, term: term)
                let descPy = pinyinMultiplier(full: entry.descFullPinyin, initials: entry.descInitials, term: term)
                let descMult = max(descDirect, descPy)
                if descMult > 0 {
                    termScore += 50 * descMult
                    termMatched = true
                    matchedFields.insert(.description)
                    if descPy > descDirect { pinyinMatched = true }
                }

                // Tags: best per-tag
                var tagMult = 0.0
                for tag in entry.normTags {
                    let m = fieldMultiplier(text: tag, compactText: tag, term: term)
                    if m > tagMult { tagMult = m }
                }
                if tagMult > 0 {
                    termScore += 60 * tagMult
                    termMatched = true
                    matchedFields.insert(.tag)
                }

                // Body
                let bodyMult = fieldMultiplier(text: entry.normBody, compactText: entry.compactBody, term: term)
                if bodyMult > 0 {
                    termScore += 20 * bodyMult
                    termMatched = true
                    matchedFields.insert(.body)
                }

                if !termMatched {
                    allTermsMatched = false
                    break
                }
                total += termScore
            }

            if !allTermsMatched { continue }

            let base = freeTerms.isEmpty ? 10.0 : total
            let useBonus = 1.0 + 0.3 * Double(min(max(p.useCount, 0), 10)) / 10.0
            var recencyBonus = 1.0
            if let used = p.lastUsedAt {
                let age = now.timeIntervalSince(used)
                if age <= 24 * 3600 { recencyBonus = 1.15 }
                else if age <= 7 * 24 * 3600 { recencyBonus = 1.08 }
                else if age <= 30 * 24 * 3600 { recencyBonus = 1.03 }
            }
            let score = base * useBonus * recencyBonus
            hits.append(SearchHit(prompt: p, score: score, matchedFields: matchedFields, pinyinMatched: pinyinMatched))
        }

        return hits.sorted { a, b in
            if a.prompt.pinned != b.prompt.pinned { return a.prompt.pinned && !b.prompt.pinned }
            if a.score != b.score { return a.score > b.score }
            if a.prompt.updatedAt != b.prompt.updatedAt { return a.prompt.updatedAt > b.prompt.updatedAt }
            return a.prompt.title < b.prompt.title
        }
    }
}
