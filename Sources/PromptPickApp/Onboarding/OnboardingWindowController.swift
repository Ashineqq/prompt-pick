import AppKit
import SwiftUI

@MainActor
final class OnboardingWindowController: NSWindowController {
    let model: AppModel

    init(model: AppModel) {
        self.model = model
        super.init(window: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func ensureWindow() {
        if window != nil { return }
        let rect = NSRect(x: 0, y: 0, width: 560, height: 440)
        let win = NSWindow(
            contentRect: rect,
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "欢迎使用 PromptPick"
        win.isReleasedWhenClosed = false
        win.backgroundColor = .windowBackgroundColor
        win.delegate = self
        let hosting = NSHostingView(rootView: OnboardingView(model: model) { [weak self] in
            guard let self else { return }
            self.markCompleted()
            self.window?.close()
        })
        hosting.frame = NSRect(origin: .zero, size: rect.size)
        win.contentView = hosting
        win.center()
        self.window = win
    }

    private func markCompleted() {
        if !model.config.onboardingCompleted {
            model.config.onboardingCompleted = true
            model.saveConfig()
        }
    }

    func show() {
        ensureWindow()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        showWindow(nil)
    }
}

extension OnboardingWindowController: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        markCompleted()
    }
}
