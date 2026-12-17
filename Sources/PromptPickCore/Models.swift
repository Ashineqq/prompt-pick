import Foundation

// MARK: - Prompt

public struct Prompt: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var title: String
    public var description: String
    public var body: String
    public var categoryID: UUID?
    public var tags: [String]
    public var pinned: Bool
    public var createdAt: Date
    public var updatedAt: Date
    public var lastUsedAt: Date?
    public var useCount: Int
    /// 首次启动写入的 3 条示例；不随导出文件导出，可在设置里一键清空。
    public var isExample: Bool

    public init(
        id: UUID = UUID(),
        title: String,
        description: String = "",
        body: String,
        categoryID: UUID? = nil,
        tags: [String] = [],
        pinned: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        lastUsedAt: Date? = nil,
        useCount: Int = 0,
        isExample: Bool = false
    ) {
        self.id = id
        self.title = title
        self.description = description
        self.body = body
        self.categoryID = categoryID
        self.tags = tags
        self.pinned = pinned
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.lastUsedAt = lastUsedAt
        self.useCount = useCount
        self.isExample = isExample
    }

    public var variables: [PromptVariable] {
        VariableParser.variables(in: body)
    }
}

// MARK: - PromptCategory

public struct PromptCategory: Identifiable, Codable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var sortOrder: Int
    public var createdAt: Date

    public init(id: UUID = UUID(), name: String, sortOrder: Int = 0, createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.sortOrder = sortOrder
        self.createdAt = createdAt
    }
}

// MARK: - Variables

public struct PromptVariable: Equatable, Hashable, Sendable {
    public let name: String
    public let defaultValue: String

    public init(name: String, defaultValue: String = "") {
        self.name = name
        self.defaultValue = defaultValue
    }
}

// MARK: - Search

public enum SearchField: String, Hashable, Sendable {
    case title
    case description
    case tag
    case body
}

public struct SearchHit: Identifiable, Hashable, Sendable {
    public var id: UUID { prompt.id }
    public let prompt: Prompt
    public let score: Double
    public let matchedFields: Set<SearchField>
    public let pinyinMatched: Bool

    public init(prompt: Prompt, score: Double, matchedFields: Set<SearchField>, pinyinMatched: Bool = false) {
        self.prompt = prompt
        self.score = score
        self.matchedFields = matchedFields
        self.pinyinMatched = pinyinMatched
    }
}

// MARK: - AI

public struct AIConfig: Codable, Equatable, Sendable {
    public var baseURL: String
    public var model: String
    public var timeout: TimeInterval
    public var includeBody: Bool

    public init(
        baseURL: String = "https://api.deepseek.com",
        model: String = "deepseek-flash",
        timeout: TimeInterval = 15,
        includeBody: Bool = false
    ) {
        self.baseURL = baseURL
        self.model = model
        self.timeout = timeout
        self.includeBody = includeBody
    }
}

public struct AIRec: Codable, Equatable, Hashable, Sendable {
    public var promptID: UUID
    public var reason: String

    public init(promptID: UUID, reason: String) {
        self.promptID = promptID
        self.reason = reason
    }
}

public enum AIServiceError: LocalizedError, Equatable, Sendable {
    case notConfigured
    case invalidKey
    case rateLimited
    case server(String)
    case network(String)
    case timeout
    case decoding(String)
    case cancelled
    case refused(String)

    public var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "还没配置 AI 推荐，去设置里填 Base URL、Model 和 API Key。"
        case .invalidKey:
            return "模型服务没有接受这个 API Key，去设置里检查一下。"
        case .rateLimited:
            return "模型服务现在有点忙，等几秒再试，或先用关键词搜索。"
        case .server(let message):
            return "模型服务返回了错误：\(message)"
        case .network(let message):
            return "连不上你配置的模型服务，检查网络和 Base URL。\(message.isEmpty ? "" : "（\(message)）")"
        case .timeout:
            return "等了 15 秒还没结果。检查一下网络，或者改用关键词搜索。"
        case .decoding(let message):
            return "模型没有按约定给出推荐，可以重试或换一个模型。\(message.isEmpty ? "" : "（\(message)）")"
        case .cancelled:
            return "已取消。"
        case .refused(let message):
            return message.isEmpty ? "模型服务拒绝了这次请求。" : message
        }
    }
}

// MARK: - Import / Export

public enum ImportMode: String, Sendable {
    case overwrite
    case merge
}

public struct ImportReport: Equatable, Sendable {
    public let imported: Int
    public let skipped: Int
    /// 仅在本次导入结果里展示的冲突标题；不写库、不写标签。
    public let conflicts: [String]
    public let message: String

    public init(imported: Int, skipped: Int, conflicts: [String] = [], message: String = "") {
        self.imported = imported
        self.skipped = skipped
        self.conflicts = conflicts
        self.message = message
    }
}

// MARK: - App Config

public struct AppConfig: Codable, Equatable, Sendable {
    /// Carbon virtual key codes + modifier masks.
    /// Defaults: Control+C = keyCode 8 / mask 4096; Control+` = keyCode 50 / mask 4096.
    public var hotKeyKeyCode: UInt32
    public var hotKeyModifiers: UInt32
    public var fallbackKeyCode: UInt32
    public var fallbackModifiers: UInt32
    public var hotKeyEnabled: Bool
    public var terminalDowngradeEnabled: Bool
    public var ideDowngradeEnabled: Bool
    public var restoreClipboardAfterPaste: Bool
    public var selectedTextPrefill: Bool
    public var onboardingCompleted: Bool
    public var ai: AIConfig

    public init(
        hotKeyKeyCode: UInt32 = 8,
        hotKeyModifiers: UInt32 = 4096,
        fallbackKeyCode: UInt32 = 50,
        fallbackModifiers: UInt32 = 4096,
        hotKeyEnabled: Bool = true,
        terminalDowngradeEnabled: Bool = true,
        ideDowngradeEnabled: Bool = false,
        restoreClipboardAfterPaste: Bool = false,
        selectedTextPrefill: Bool = true,
        onboardingCompleted: Bool = false,
        ai: AIConfig = AIConfig()
    ) {
        self.hotKeyKeyCode = hotKeyKeyCode
        self.hotKeyModifiers = hotKeyModifiers
        self.fallbackKeyCode = fallbackKeyCode
        self.fallbackModifiers = fallbackModifiers
        self.hotKeyEnabled = hotKeyEnabled
        self.terminalDowngradeEnabled = terminalDowngradeEnabled
        self.ideDowngradeEnabled = ideDowngradeEnabled
        self.restoreClipboardAfterPaste = restoreClipboardAfterPaste
        self.selectedTextPrefill = selectedTextPrefill
        self.onboardingCompleted = onboardingCompleted
        self.ai = ai
    }
}
