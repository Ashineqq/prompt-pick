import AppKit
import SwiftUI

/// 轻量提示：非激活小面板，不抢焦点，约 1.6s 自动消失。
@MainActor
final class HUDController {

    private var panel: NSPanel?
    private var dismissTask: Task<Void, Never>?

    func show(message: String) {
        dismissTask?.cancel()
        let p = panel ?? makePanel()
        panel = p

        let text = message
        let view = HUDView(message: text)
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(x: 0, y: 0, width: 360, height: 44)
        p.contentView = hosting

        if let screen = NSScreen.main ?? NSScreen.screens.first {
            let vf = screen.visibleFrame
            let w: CGFloat = 360
            let h: CGFloat = 44
            p.setFrame(
                NSRect(x: vf.midX - w / 2, y: vf.minY + 36, width: w, height: h),
                display: false
            )
        }
        p.orderFrontRegardless()

        dismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            guard !Task.isCancelled else { return }
            self?.panel?.orderOut(nil)
        }
    }

    func hide() {
        dismissTask?.cancel()
        panel?.orderOut(nil)
    }

    private func makePanel() -> NSPanel {
        let p = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 44),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.level = .popUpMenu
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.ignoresMouseEvents = true
        return p
    }
}

private struct HUDView: View {
    let message: String

    var body: some View {
        Text(message)
            .font(PPFont.small)
            .foregroundStyle(Color.primary)
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.86)))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
            )
            .shadow(color: Color.black.opacity(0.10), radius: 6, y: 2)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
