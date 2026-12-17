import AppKit

@MainActor
final class StatusBarController: NSObject {

    var onShowPanel: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onShowOnboarding: (() -> Void)?
    var onQuit: (() -> Void)?

    /// 菜单里“呼出面板”的热键文案，如 ⌃C；由 AppDelegate 在配置变化时刷新。
    var hotkeyLabel: String = "⌃C" {
        didSet { rebuildMenu() }
    }

    private var statusItem: NSStatusItem?
    private var menu: NSMenu?

    override init() {
        super.init()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item
        if let button = item.button {
            button.image = NSImage(systemSymbolName: "text.bubble", accessibilityDescription: "PromptPick")
            button.image?.isTemplate = true
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }
        rebuildMenu()
    }

    func rebuildMenu() {
        let m = NSMenu()
        m.addItem(menuItem(title: "打开面板 \(hotkeyLabel)", action: #selector(showPanelItem), keyEquivalent: ""))
        m.addItem(.separator())
        m.addItem(menuItem(title: "设置…", action: #selector(openSettingsItem), keyEquivalent: ","))
        m.addItem(menuItem(title: "重新查看引导", action: #selector(showOnboardingItem), keyEquivalent: ""))
        m.addItem(.separator())
        m.addItem(menuItem(title: "退出 PromptPick", action: #selector(quitItem), keyEquivalent: "q"))
        menu = m
    }

    private func menuItem(title: String, action: Selector, keyEquivalent: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.target = self
        return item
    }

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        let isRight = event?.type == .rightMouseDown
        let isControlClick = event?.modifierFlags.contains(.control) == true
        if isRight || isControlClick {
            rebuildMenu()
            if let item = statusItem, let menu {
                item.popUpMenu(menu)
            }
        } else {
            onShowPanel?()
        }
    }

    @objc private func showPanelItem() { onShowPanel?() }
    @objc private func openSettingsItem() { onOpenSettings?() }
    @objc private func showOnboardingItem() { onShowOnboarding?() }
    @objc private func quitItem() {
        if let onQuit { onQuit() } else { NSApp.terminate(nil) }
    }
}
