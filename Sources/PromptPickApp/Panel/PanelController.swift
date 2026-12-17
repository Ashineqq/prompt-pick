import AppKit
import SwiftUI

@MainActor
final class PanelController {

    let model: AppModel
    let viewModel: PanelViewModel
    let pasteService = PasteService()
    let hud = HUDController()

    private(set) var panel: PanelWindow
    private(set) var hostingView: NSHostingView<PanelView>

    // 无外部窗口回调：新建/编辑/设置全在面板内处理。

    private var targetPID: pid_t?
    private var lastExternalPID: pid_t?

    private var localKeyMonitor: Any?

    var isVisible: Bool { panel.isVisible }

    init(model: AppModel) {
        self.model = model
        self.viewModel = PanelViewModel(model: model)

        let panel = PanelWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 548))
        self.panel = panel

        let hosting = NSHostingView(rootView: PanelView(viewModel: viewModel, model: model))
        hosting.frame = NSRect(x: 0, y: 0, width: 820, height: 548)
        hosting.autoresizingMask = [.width, .height]
        self.hostingView = hosting
        panel.contentView = hosting
        panel.applyCornerRounding(to: hosting)

        viewModel.onUse = { [weak self] prompt, text in
            self?.deliver(promptID: prompt.id, text: text)
        }

        // 预热一次离屏布局，之后呼出只做显隐
        panel.layoutIfNeeded()
        hosting.layoutSubtreeIfNeeded()
    }

    // MARK: - 显隐

    func toggle() {
        if panel.isVisible {
            hide()
        } else {
            show()
        }
    }

    func show() {
        recordTargetPID()
        viewModel.resetForShow()
        positionPanel()
        installMonitors()
        panel.makeKeyAndOrderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
            guard let self, self.panel.isVisible else { return }
            guard self.viewModel.editor == nil, self.viewModel.settingsTab == nil else { return }
            self.viewModel.focusSearch()
            if let field = self.findFirstTextField(in: self.hostingView) {
                self.panel.makeFirstResponder(field)
            }
        }
    }

    func hide() {
        viewModel.clearTransientViews()
        viewModel.cancelAI()
        removeMonitors()
        panel.orderOut(nil)
    }

    /// 确保面板可见（已可见不重置搜索状态）；不可见时走正常呼出重置。
    private func ensureVisible() {
        if !panel.isVisible {
            show()
        }
    }

    func showNewPrompt() {
        ensureVisible()
        viewModel.startNewPrompt()
    }

    func showEdit(promptID: UUID) {
        ensureVisible()
        viewModel.startEdit(promptID: promptID)
    }

    func showSettings(tab: SettingsTab = .general) {
        ensureVisible()
        viewModel.openSettings(tab)
    }

    private func recordTargetPID() {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        if let front = NSWorkspace.shared.frontmostApplication?.processIdentifier, front != selfPID {
            lastExternalPID = front
            targetPID = front
        } else {
            targetPID = lastExternalPID
        }
    }

    private func positionPanel() {
        let screen = screenForActiveWindow() ?? screenForMouse() ?? NSScreen.main ?? NSScreen.screens.first
        guard let screen else { return }
        let vf = screen.visibleFrame
        let w: CGFloat = 820
        let h: CGFloat = 548
        let x = vf.midX - w / 2
        var y = vf.maxY - vf.height * 0.16 - h
        y = max(vf.minY + 8, y)
        panel.setFrame(NSRect(x: x, y: y, width: w, height: h), display: true)
    }

    private func screenForMouse() -> NSScreen? {
        let loc = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(loc) }
    }

    private func screenForActiveWindow() -> NSScreen? {
        guard let targetPID,
              let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        let mainHeight = NSScreen.screens.first?.frame.height ?? 0
        for info in list {
            guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t, ownerPID == targetPID else { continue }
            if let layer = info[kCGWindowLayer as String] as? Int, layer != 0 { continue }
            guard let bounds = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = bounds["X"], let y = bounds["Y"],
                  let w = bounds["Width"], let h = bounds["Height"],
                  w > 0, h > 0
            else { continue }
            // CG 窗口坐标：左上原点、y 向下；转 AppKit（左下原点）
            let point = NSPoint(x: x + w / 2, y: mainHeight - (y + h / 2))
            if let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) {
                return screen
            }
        }
        return nil
    }

    private func findFirstTextField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField { return field }
        for sub in view.subviews {
            if let found = findFirstTextField(in: sub) { return found }
        }
        return nil
    }

    // MARK: - 交付（纯复制原文到剪贴板）

    private func deliver(promptID: UUID, text: String) {
        model.recordUse(id: promptID)
        pasteService.copy(text: text)
        hide()
        hud.show(message: "已复制")
    }

    // MARK: - 监听

    private func installMonitors() {
        removeMonitors()

        // 不装鼠标外点关闭：系统截图选框（⌘⇧4）等面板外按下不应关掉面板。
        // 面板只经 Esc、复制后、热键 toggle 或显式操作关闭。
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleKeyDown(event)
        }
    }

    private func removeMonitors() {
        if let localKeyMonitor {
            NSEvent.removeMonitor(localKeyMonitor)
            self.localKeyMonitor = nil
        }
    }

    private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
        guard panel.isVisible, panel.isKeyWindow else { return event }
        // 输入法组字中：所有按键交给输入法（尤其回车不能误触发使用）
        if let textView = NSApp.keyWindow?.firstResponder as? NSTextView, textView.hasMarkedText() {
            return event
        }

        let vm = viewModel
        let cmd = event.modifierFlags.contains(.command)
        let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let keyCode = event.keyCode

        // 编辑器打开：只拦截 ⌘S 保存与 Esc 取消，其余按键归表单（组字已在上面放行）。
        if vm.editor != nil {
            if cmd && chars == "s" {
                vm.saveEditor()
                return nil
            }
            if keyCode == 53 {
                vm.cancelEditor()
                return nil
            }
            return event
        }

        // 设置页打开：Esc / ⌘, 返回搜索页，其余归设置内容。
        if vm.settingsTab != nil {
            if keyCode == 53 {
                vm.closeSettings()
                return nil
            }
            if cmd && chars == "," {
                vm.closeSettings()
                return nil
            }
            return event
        }

        // 分类条内联输入进行中：按键归输入框（Enter 提交 / Esc 由字段处理）。
        if vm.isCategoryInputActive {
            return event
        }

        if cmd {
            if keyCode == 36 || keyCode == 76 { // ⌘↩ 与 ↩ 同为复制原文
                vm.useSelected()
                return nil
            }
            switch chars {
            case "n":
                vm.startNewPrompt()
                return nil
            case "e", "y":
                if let id = vm.selectedPrompt?.id {
                    vm.startEdit(promptID: id)
                }
                return nil
            case ",":
                vm.openSettings(.general)
                return nil
            case "i":
                if vm.mode == .ai { vm.exitAI() } else { vm.triggerAI() }
                return nil
            default:
                return event
            }
        }

        switch keyCode {
        case 126: // ↑
            vm.moveSelection(by: -1)
            return nil
        case 125: // ↓
            vm.moveSelection(by: 1)
            return nil
        case 36, 76: // ↩ 复制原文
            vm.useSelected()
            return nil
        case 48: // Tab
            if vm.mode == .ai { vm.exitAI() } else { vm.triggerAI() }
            return nil
        case 53: // Esc
            if vm.mode == .ai {
                vm.exitAI()
            } else {
                hide()
            }
            return nil
        default:
            return event
        }
    }
}
