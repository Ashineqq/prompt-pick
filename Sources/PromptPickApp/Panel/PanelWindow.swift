import AppKit

/// 悬浮面板窗口：无边框非激活、可成 key、浮于全屏与所有 Space。
/// borderless 避免 titled 标题栏区域留出的透明外框；圆角由 contentView 图层裁剪。
final class PanelWindow: NSPanel {

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        isReleasedWhenClosed = false
        isFloatingPanel = true
        applyCornerRounding(to: contentView)
    }

    func applyCornerRounding(to view: NSView?) {
        guard let view else { return }
        view.wantsLayer = true
        view.layer?.cornerRadius = 18
        view.layer?.masksToBounds = true
    }
}
