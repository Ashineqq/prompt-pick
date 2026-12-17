import AppKit
import ApplicationServices
import Carbon
import Foundation

enum PasteResult: Equatable {
    case pasted
    case copiedOnly(reason: String?)
}

/// 剪贴板写入 + ⌘V 合成 + 辅助功能检查/授权 + 读选中文字。
@MainActor
final class PasteService {

    static var isAccessibilityTrusted: Bool { AXIsProcessTrusted() }

    static func requestAccessibilityTrust() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    /// 仅写入剪贴板，返回写入后的 changeCount。
    @discardableResult
    func copy(text: String) -> Int {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        return pb.changeCount
    }

    /// 完整粘贴流程：写剪贴板 → 等 60ms → 校验目标/安全输入/授权 → 合成 ⌘V。
    /// 任何失败都停留在“已复制”。
    func paste(
        text: String,
        targetPID: pid_t?,
        restoreClipboardAfterPaste: Bool = false
    ) async -> PasteResult {
        let pb = NSPasteboard.general
        let originalString = pb.string(forType: .string)
        let changeCount = copy(text: text)

        guard Self.isAccessibilityTrusted else {
            return .copiedOnly(reason: "还没开辅助功能，已复制，去原 App 按 ⌘V 粘贴")
        }
        guard !IsSecureEventInputEnabled() else {
            return .copiedOnly(reason: "当前处于安全输入状态，已复制到剪贴板")
        }
        if let targetPID {
            guard NSRunningApplication(processIdentifier: targetPID) != nil else {
                return .copiedOnly(reason: "原 App 已关闭，已复制到剪贴板")
            }
            let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
            let selfPID = ProcessInfo.processInfo.processIdentifier
            if frontPID == selfPID {
                NSRunningApplication(processIdentifier: targetPID)?.activate()
                try? await Task.sleep(nanoseconds: 60_000_000)
            } else if frontPID != targetPID {
                return .copiedOnly(reason: "已切换到别的 App，已复制到剪贴板")
            }
        }

        try? await Task.sleep(nanoseconds: 60_000_000)

        // 合成前再次确认安全输入未变化
        guard !IsSecureEventInputEnabled() else {
            return .copiedOnly(reason: "当前处于安全输入状态，已复制到剪贴板")
        }
        guard synthesizeCommandV() else {
            return .copiedOnly(reason: "没粘贴上，内容已复制，按 ⌘V 手动粘贴")
        }

        if restoreClipboardAfterPaste, let originalString {
            let expected = pb.changeCount
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) {
                guard pb.changeCount == expected else { return }
                pb.clearContents()
                pb.setString(originalString, forType: .string)
            }
            _ = changeCount
        }
        return .pasted
    }

    private func synthesizeCommandV() -> Bool {
        let source = CGEventSource(stateID: .combinedSessionState)
        guard let down = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false)
        else { return false }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        // 按下/抬起间隔约 8ms
        Thread.sleep(forTimeInterval: 0.008)
        up.post(tap: .cghidEventTap)
        return true
    }

    /// 读当前聚焦元素的选中文字；拿不到返回 nil。带 150ms 超时，不模拟 ⌘C。
    func selectedText() -> String? {
        guard Self.isAccessibilityTrusted, !IsSecureEventInputEnabled() else { return nil }
        let semaphore = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var result: String?
        DispatchQueue.global(qos: .userInitiated).async {
            result = Self.readSelectedTextSync()
            semaphore.signal()
        }
        guard semaphore.wait(timeout: .now() + 0.15) == .success else { return nil }
        let trimmed = result?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : result
    }

    nonisolated private static func readSelectedTextSync() -> String? {
        let systemWide = AXUIElementCreateSystemWide()
        var focusedAppRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focusedAppRef) == .success,
              let focusedRef = focusedAppRef
        else { return nil }
        // systemWide 返回聚焦 App；再从 App 取聚焦元素。取不到时直接用该元素兜底。
        var focused = focusedRef as! AXUIElement
        var elementRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(focused, kAXFocusedUIElementAttribute as CFString, &elementRef) == .success,
           let elementRef {
            focused = elementRef as! AXUIElement
        }
        var textRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(focused, kAXSelectedTextAttribute as CFString, &textRef) == .success,
              let text = textRef as? String, !text.isEmpty
        else { return nil }
        return String(text.prefix(200))
    }
}
