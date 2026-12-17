import AppKit
import PromptPickCore
import SwiftUI

enum SettingsTab: String, CaseIterable {
    case general
    case shortcuts
    case ai
    case data
}

/// 可嵌入面板的设置内容（无窗口外壳、无背景，玻璃底由外层面板提供）。
struct SettingsContentView: View {
    @ObservedObject var model: AppModel

    @State private var tabInternal: SettingsTab
    private let externalTab: Binding<SettingsTab>?

    @State private var hotKeyEnabled = true
    @State private var terminalDowngrade = true
    @State private var ideDowngrade = false

    @State private var baseURL = "https://api.deepseek.com"
    @State private var modelName = "deepseek-flash"
    @State private var apiKeyText = ""
    @State private var includeBody = false
    @State private var aiTesting = false
    @State private var aiMessage: String?
    @State private var aiError: String?

    @State private var axTrusted = false
    @State private var showDeleteExamplesConfirm = false

    init(
        model: AppModel,
        initialTab: SettingsTab = .general,
        externalTab: Binding<SettingsTab>? = nil
    ) {
        self.model = model
        self.externalTab = externalTab
        _tabInternal = State(initialValue: initialTab)
        _hotKeyEnabled = State(initialValue: model.config.hotKeyEnabled)
        _terminalDowngrade = State(initialValue: model.config.terminalDowngradeEnabled)
        _ideDowngrade = State(initialValue: model.config.ideDowngradeEnabled)
        _baseURL = State(initialValue: model.config.ai.baseURL)
        _modelName = State(initialValue: model.config.ai.model)
        _includeBody = State(initialValue: model.config.ai.includeBody)
        _apiKeyText = State(initialValue: model.apiKey)
    }

    private var tabBinding: Binding<SettingsTab> {
        externalTab ?? $tabInternal
    }

    var body: some View {
        VStack(spacing: 0) {
            tabBar
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 6)

            Divider()

            ScrollView {
                Group {
                    switch tabBinding.wrappedValue {
                    case .general: generalTab
                    case .shortcuts: shortcutsTab
                    case .ai: aiTab
                    case .data: dataTab
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
            }
        }
        .onAppear { refreshAccessibility() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshAccessibility()
        }
        .alert("清空示例 Prompt？", isPresented: $showDeleteExamplesConfirm) {
            Button("清空", role: .destructive) { model.deleteExamplePrompts() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只删除首次启动写入的示例，不影响你自己新建的 Prompt。")
                .font(PPFont.small)
        }
    }

    // MARK: - 页签栏

    private var tabBar: some View {
        HStack(spacing: 6) {
            tabButton("通用", tab: .general)
            tabButton("快捷键", tab: .shortcuts)
            tabButton("AI 推荐", tab: .ai)
            tabButton("数据", tab: .data)
            Spacer()
        }
    }

    private func tabButton(_ title: String, tab: SettingsTab) -> some View {
        let selected = tabBinding.wrappedValue == tab
        return Button {
            tabBinding.wrappedValue = tab
        } label: {
            Text(title)
                .font(selected ? PPFont.subheading : PPFont.body)
                .foregroundStyle(selected ? PPTheme.accent : Color.primary)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(
                    Capsule().fill(selected ? PPTheme.accentSoft : Color.clear)
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .ppPointer()
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(PPFont.heading)
    }

    private func settingToggle(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(title, isOn: isOn)
            .font(PPFont.body)
            .frame(minHeight: 32)
            .contentShape(Rectangle())
            .ppPointer()
    }

    // MARK: - 通用

    private var generalTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionTitle("通用")

            HStack(spacing: 10) {
                Image(systemName: axTrusted ? "checkmark.circle.fill" : "exclamationmark.circle")
                    .font(PPFont.body)
                    .foregroundStyle(axTrusted ? Color.green : Color.orange)
                Text(axTrusted ? "辅助功能已授权" : "辅助功能未授权")
                    .font(PPFont.body)
                Spacer()
                Button("打开系统设置") { openAccessibilitySettings() }
                    .font(PPFont.body)
                    .frame(height: 32)
                    .ppPointer()
            }
            .frame(minHeight: 32)

            Text("辅助功能仅用于终端里双击/长按呼出；不授权也能正常复制。")
                .font(PPFont.small)
                .foregroundStyle(PPTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - 快捷键

    private var shortcutsTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionTitle("快捷键")

            keyRow(title: "主热键", keyCode: model.config.hotKeyKeyCode, modifiers: model.config.hotKeyModifiers)
            keyRow(title: "备用热键", keyCode: model.config.fallbackKeyCode, modifiers: model.config.fallbackModifiers)

            settingToggle("启用全局热键", isOn: $hotKeyEnabled)
                .onChange(of: hotKeyEnabled) { _, _ in saveShortcuts() }
            settingToggle("在终端 App 里改用双击/长按触发", isOn: $terminalDowngrade)
                .onChange(of: terminalDowngrade) { _, _ in saveShortcuts() }
            settingToggle("同时把常见 IDE 加入终端降级名单", isOn: $ideDowngrade)
                .onChange(of: ideDowngrade) { _, _ in saveShortcuts() }
                .disabled(!terminalDowngrade)

            HStack {
                Spacer()
                Button("恢复默认（⌃C / ⌃`）") { restoreDefaultHotKeys() }
                    .font(PPFont.body)
                    .frame(height: 32)
                    .ppPointer()
            }
        }
    }

    private func keyRow(title: String, keyCode: UInt32, modifiers: UInt32) -> some View {
        HStack(spacing: 10) {
            Text(title)
                .font(PPFont.body)
            Spacer()
            Text(formatHotKey(keyCode: keyCode, modifiers: modifiers))
                .font(PPFont.mono)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(0.06))
                )
        }
        .frame(minHeight: 32)
    }

    private func formatHotKey(keyCode: UInt32, modifiers: UInt32) -> String {
        var symbols = ""
        if modifiers & 4096 != 0 { symbols += "⌃" }
        if modifiers & 2048 != 0 { symbols += "⌥" }
        if modifiers & 512 != 0 { symbols += "⇧" }
        if modifiers & 256 != 0 { symbols += "⌘" }
        let names: [UInt32: String] = [
            0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
            11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2",
            20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "8", 26: "7", 27: "-", 28: "9", 29: "0",
            31: "O", 32: "U", 33: "I", 34: "P", 35: "L", 37: "J", 38: "K",
            39: ":", 40: "\"", 41: ";", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".",
            49: "Space", 50: "`", 51: "⌫",
        ]
        let key = names[keyCode] ?? "键码 \(keyCode)"
        return symbols + key
    }

    // MARK: - AI 推荐

    private var aiTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionTitle("AI 推荐")

            labeledField("Base URL", text: $baseURL, placeholder: "https://api.deepseek.com")
            labeledField("Model", text: $modelName, placeholder: "deepseek-flash")
            labeledField("API Key", text: $apiKeyText, placeholder: "填入你的 API Key", secure: true)

            settingToggle("请求中包含 Prompt 正文", isOn: $includeBody)

            Text("Key 只存在本机配置文件（0600），不进导出文件。")
                .font(PPFont.small)
                .foregroundStyle(PPTheme.secondaryText)

            if let aiMessage {
                Text(aiMessage)
                    .font(PPFont.small)
                    .foregroundStyle(.green)
            }
            if let aiError {
                Text(aiError)
                    .font(PPFont.small)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                Button {
                    saveAI(showMessage: true)
                } label: {
                    Text("保存")
                        .font(PPFont.body)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .frame(height: 32)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(PPTheme.accent.opacity(aiTesting ? 0.5 : 1)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(aiTesting)
                .ppPointer()

                Button {
                    testConnection()
                } label: {
                    HStack(spacing: 6) {
                        if aiTesting {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(aiTesting ? "测试中…" : "测试连接")
                            .font(PPFont.body)
                    }
                    .foregroundStyle(Color.primary)
                    .padding(.horizontal, 14)
                    .frame(height: 32)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(aiTesting ? 0.04 : 0.07)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(aiTesting)
                .ppPointer()
                Spacer()
            }
        }
    }

    private func labeledField(_ title: String, text: Binding<String>, placeholder: String, secure: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(PPFont.small)
                .foregroundStyle(PPTheme.secondaryText)
            if secure {
                SecureField(placeholder, text: text)
                    .font(PPFont.body)
                    .textFieldStyle(.roundedBorder)
            } else {
                TextField(placeholder, text: text)
                    .font(PPFont.body)
                    .textFieldStyle(.roundedBorder)
            }
        }
    }

    // MARK: - 数据

    private var dataTab: some View {
        VStack(alignment: .leading, spacing: 16) {
            sectionTitle("数据")

            HStack(spacing: 10) {
                Button("导出 JSON…") { ImportExportHelper.exportLibrary(model: model) }
                    .font(PPFont.body)
                    .frame(height: 32)
                    .ppPointer()
                Button("导入 JSON…") { ImportExportHelper.importLibrary(model: model) }
                    .font(PPFont.body)
                    .frame(height: 32)
                    .ppPointer()
                Spacer()
            }
            Divider()
            HStack(spacing: 10) {
                Button(role: .destructive) {
                    showDeleteExamplesConfirm = true
                } label: {
                    Text("清空示例 Prompt")
                        .font(PPFont.body)
                        .frame(height: 32)
                }
                .ppPointer()
                .disabled(model.prompts.first { $0.isExample } == nil)
                Spacer()
            }
        }
    }

    // MARK: - 保存与同步

    private func postConfigChanged() {
        NotificationCenter.default.post(
            name: Notification.Name("PromptPickConfigChanged"),
            object: nil
        )
    }

    private func saveShortcuts() {
        model.config.hotKeyEnabled = hotKeyEnabled
        model.config.terminalDowngradeEnabled = terminalDowngrade
        model.config.ideDowngradeEnabled = ideDowngrade
        model.saveConfig()
        postConfigChanged()
    }

    private func restoreDefaultHotKeys() {
        model.config.hotKeyKeyCode = 8
        model.config.hotKeyModifiers = 4096
        model.config.fallbackKeyCode = 50
        model.config.fallbackModifiers = 4096
        model.saveConfig()
        postConfigChanged()
    }

    private func saveAI(showMessage: Bool) {
        model.updateAIConfig(AIConfig(
            baseURL: baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
            model: modelName.trimmingCharacters(in: .whitespacesAndNewlines),
            timeout: model.config.ai.timeout,
            includeBody: includeBody
        ))
        model.saveAPIKey(apiKeyText)
        postConfigChanged()
        if showMessage {
            aiError = nil
            aiMessage = "已保存"
        }
    }

    private func testConnection() {
        saveAI(showMessage: false)
        aiTesting = true
        aiMessage = nil
        aiError = nil
        Task { @MainActor in
            do {
                try await model.testAIConnection()
                aiTesting = false
                aiMessage = "连接成功"
            } catch {
                aiTesting = false
                aiError = error.localizedDescription
            }
        }
    }

    // MARK: - 辅助功能授权

    private func refreshAccessibility() {
        axTrusted = AXIsProcessTrusted()
    }

    private func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        refreshAccessibility()
    }
}
