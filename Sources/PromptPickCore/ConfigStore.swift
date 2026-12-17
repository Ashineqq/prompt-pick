import Foundation

public final class ConfigStore: @unchecked Sendable {
    private let defaults: UserDefaults
    public let appSupportDirectory: URL
    private let configKey = "PromptPick.config.v1"

    public init(defaults: UserDefaults = .standard, appSupportDirectory: URL = ConfigStore.defaultAppSupportDirectory) {
        self.defaults = defaults
        self.appSupportDirectory = appSupportDirectory
        try? FileManager.default.createDirectory(at: appSupportDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: appSupportDirectory.path)
    }

    public var config: AppConfig {
        get {
            guard let data = defaults.data(forKey: configKey),
                  let decoded = try? JSONDecoder().decode(AppConfig.self, from: data) else { return AppConfig() }
            return decoded
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: configKey)
            }
        }
    }

    private var apiKeyURL: URL {
        appSupportDirectory.appendingPathComponent("ai-config.json")
    }

    public func loadAPIKey() -> String {
        let url = apiKeyURL
        guard let data = try? Data(contentsOf: url),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let key = obj["apiKey"] as? String else { return "" }
        // Tighten permissions if a copy loosened them.
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return key
    }

    public func saveAPIKey(_ key: String) {
        let dir = appSupportDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)

        let url = apiKeyURL
        guard let data = try? JSONSerialization.data(withJSONObject: ["apiKey": key], options: [.prettyPrinted]) else { return }
        let tmp = dir.appendingPathComponent(".ai-config.json.tmp.\(UUID().uuidString)")
        let created = FileManager.default.createFile(atPath: tmp.path, contents: data, attributes: [.posixPermissions: 0o600])
        if !created {
            // Fallback: atomic write then chmod.
            try? data.write(to: url, options: [.atomic])
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return
        }
        do {
            if FileManager.default.fileExists(atPath: url.path) {
                _ = try FileManager.default.replaceItem(at: url, withItemAt: tmp, backupItemName: nil, options: [], resultingItemURL: nil)
            } else {
                try FileManager.default.moveItem(at: tmp, to: url)
            }
        } catch {
            try? FileManager.default.removeItem(at: tmp)
            try? data.write(to: url, options: [.atomic])
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
    }

    public static var defaultAppSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("PromptPick", isDirectory: true)
    }

    public static var defaultDatabaseURL: URL {
        defaultAppSupportDirectory.appendingPathComponent("promptpick.sqlite3")
    }
}
