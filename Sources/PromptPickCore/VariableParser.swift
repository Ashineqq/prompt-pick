import Foundation

/// Linear single-pass variable parser. See docs 00 §3.3/§3.9 and 03 §8.
public enum VariableParser {

    enum Segment {
        case text(String)
        case variable(name: String, defaultValue: String)
    }

    public static func variables(in body: String) -> [PromptVariable] {
        var seen = Set<String>()
        var out: [PromptVariable] = []
        for segment in parse(body) {
            if case let .variable(name, def) = segment {
                if seen.insert(name).inserted {
                    out.append(PromptVariable(name: name, defaultValue: def))
                }
            }
        }
        return out
    }

    public static func render(_ body: String, values: [String: String]) -> String {
        var result = ""
        result.reserveCapacity(body.count)
        for segment in parse(body) {
            switch segment {
            case let .text(text):
                result += text
            case let .variable(name, def):
                if let value = values[name] {
                    result += value
                } else {
                    result += def
                }
            }
        }
        return result
    }

    /// Internal for tests / preview reuse.
    static func parse(_ body: String) -> [Segment] {
        let chars = Array(body)
        let n = chars.count
        var segments: [Segment] = []
        var text = ""
        var i = 0

        func flushText() {
            if !text.isEmpty {
                segments.append(.text(text))
                text = ""
            }
        }

        func isValidNameChar(_ c: Character) -> Bool {
            c.isLetter || c.isNumber || c == "_" || c == "-"
        }

        while i < n {
            // Escaped opening: \{{ -> literal {{
            if chars[i] == "\\", i + 2 < n, chars[i + 1] == "{", chars[i + 2] == "{" {
                text += "{{"
                i += 3
                continue
            }

            if chars[i] == "{", i + 1 < n, chars[i + 1] == "{" {
                // Attempt to find closing }} before any { inside.
                var j = i + 2
                var closeIndex: Int? = nil
                var invalidDueToBrace = false
                while j < n {
                    if chars[j] == "{", true {
                        invalidDueToBrace = true
                        break
                    }
                    if chars[j] == "}", j + 1 < n, chars[j + 1] == "}" {
                        closeIndex = j
                        break
                    }
                    j += 1
                }

                if invalidDueToBrace || closeIndex == nil {
                    text += "{{"
                    i += 2
                    continue
                }

                let close = closeIndex!
                let content = String(chars[(i + 2)..<close])
                // Split on first colon.
                var nameRaw = content
                var defaultRaw = ""
                if let colon = content.firstIndex(of: ":") {
                    nameRaw = String(content[..<colon])
                    defaultRaw = String(content[content.index(after: colon)...])
                }
                let name = nameRaw.trimmingCharacters(in: .whitespacesAndNewlines)
                let isValid = !name.isEmpty && name.allSatisfy(isValidNameChar)
                if !isValid {
                    text += "{{"
                    i += 2
                    continue
                }
                let def = defaultRaw.trimmingCharacters(in: .whitespacesAndNewlines)
                flushText()
                segments.append(.variable(name: name, defaultValue: def))
                i = close + 2
                continue
            }

            text.append(chars[i])
            i += 1
        }
        flushText()
        return segments
    }
}
