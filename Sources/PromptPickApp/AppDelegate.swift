import AppKit
import Foundation

final class AppDelegate: NSObject, NSApplicationDelegate {

    private var model: AppModel?
    private var onboardingWindow: OnboardingWindowController?
    private var statusBar: StatusBarController?
    private var panelController: PanelController?
    private var hotkeyManager: HotkeyManager?

    private var configObserver: NSObjectProtocol?
    private var openMainObserver: NSObjectProtocol?
    private var openSettingsObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let model: AppModel
        do {
            model = try AppModel()
        } catch {
            let alert = NSAlert()
            alert.messageText = "PromptPick 启动失败"
            alert.informativeText = "本地数据库打开失败：\(error.localizedDescription)"
            alert.alertStyle = .critical
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        self.model = model

        let onboardingWindow = OnboardingWindowController(model: model)
        self.onboardingWindow = onboardingWindow

        // 面板是唯一界面：新建/编辑/设置都在面板内
        let panel = PanelController(model: model)
        panelController = panel

        let hotkeyManager = HotkeyManager()
        hotkeyManager.onMainHotkey = { [weak panel] in panel?.toggle() }
        hotkeyManager.onFallbackHotkey = { [weak panel] in panel?.toggle() }
        hotkeyManager.onHotkeyRegistrationFailed = { message in
            NSLog("[PromptPick] %@", message)
        }
        hotkeyManager.start(config: model.config)
        self.hotkeyManager = hotkeyManager

        // 菜单栏
        let statusBar = StatusBarController()
        statusBar.hotkeyLabel = HotkeyManager.describe(
            keyCode: model.config.hotKeyKeyCode,
            modifiers: model.config.hotKeyModifiers
        )
        statusBar.onShowPanel = { [weak panel] in panel?.show() }
        statusBar.onOpenSettings = { [weak panel] in panel?.showSettings() }
        statusBar.onShowOnboarding = { [weak self] in self?.onboardingWindow?.show() }
        statusBar.onQuit = { NSApp.terminate(nil) }
        self.statusBar = statusBar

        // 配置变更后重新注册热键并刷新菜单文案
        configObserver = NotificationCenter.default.addObserver(
            forName: Notification.Name("PromptPickConfigChanged"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let model = self.model else { return }
                // 设置界面可能已改 model.config，也可能只写了 ConfigStore：不一致时以 ConfigStore 为准同步
                let stored = model.configStore.config
                if stored != model.config {
                    model.config = stored
                }
                self.hotkeyManager?.reload(config: model.config)
                self.statusBar?.hotkeyLabel = HotkeyManager.describe(
                    keyCode: model.config.hotKeyKeyCode,
                    modifiers: model.config.hotKeyModifiers
                )
            }
        }

        // 引导页等处请求新建：打开面板并进内联新建表单
        openMainObserver = NotificationCenter.default.addObserver(
            forName: Notification.Name("PromptPickOpenMainWindow"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.panelController?.showNewPrompt()
            }
        }

        openSettingsObserver = NotificationCenter.default.addObserver(
            forName: Notification.Name("PromptPickOpenSettings"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.panelController?.showSettings()
            }
        }

        if !model.config.onboardingCompleted {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                self?.onboardingWindow?.show()
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let configObserver {
            NotificationCenter.default.removeObserver(configObserver)
            self.configObserver = nil
        }
        if let openMainObserver {
            NotificationCenter.default.removeObserver(openMainObserver)
            self.openMainObserver = nil
        }
        if let openSettingsObserver {
            NotificationCenter.default.removeObserver(openSettingsObserver)
            self.openSettingsObserver = nil
        }
        hotkeyManager?.shutdown()
        _ = panelController
    }
}
