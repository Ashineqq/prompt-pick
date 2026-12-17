import AppKit
import ApplicationServices
import Carbon
import Foundation
import PromptPickCore

/// 全局热键（Carbon）+ 终端降级（双击/长按 Ctrl+C，经 CGEventTap）。
/// 注册/注销必须在主线程调用；CGEventTap 回调只做轻量判断并派发主线程。
final class HotkeyManager {

    var onMainHotkey: (() -> Void)?
    var onFallbackHotkey: (() -> Void)?
    var onHotkeyRegistrationFailed: ((String) -> Void)?

    private static let signature: OSType = 0x5050_4B59 // "PPKY"
    private static let mainID: UInt32 = 1
    private static let fallbackID: UInt32 = 2

    private var config: AppConfig?
    private var mainRef: EventHotKeyRef?
    private var fallbackRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private var workspaceObserver: NSObjectProtocol?

    private var downgradeActive = false

    // CGEventTap 状态（回调在主 runloop 的 tap 源上执行，另用锁兜底）
    private var tapPort: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private let tapLock = NSLock()
    private var firstPressAt: Date?
    private var swallowKeyUp = false
    private var longPressGeneration = 0
    private var ctrlCIsDown = false

    static let terminalBundleIDs: Set<String> = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "dev.warp.Warp-Stable",
        "net.kovidgoyal.kitty",
        "org.alacritty",
        "com.github.wez.wezterm",
        "com.mitchellh.ghostty",
        "co.zeit.hyper",
        "com.googlecode.iterm",
        "io.alacritty",
        "org.wezfurlong.wezterm",
        "com.termius-darwin",
        "net.sourceforge.iterm2",
        "app.terminus",
        "com.tabby",
        "fun.twoscreens.tabby",
    ]

    static let idePrefixes: [String] = [
        "com.microsoft.VSCode",
        "com.todesktop.",
        "com.jetbrains.",
        "com.novaeditor.",
        "com.submarineday.",
        "dev.zto.",
        "com.vscodium.",
        "io.github.voideditor.",
    ]

    init() {
        installEventHandlerIfNeeded()
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let self,
                  let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            else { return }
            self.handleFrontmostChange(bundleID: app.bundleIdentifier)
        }
    }

    deinit {
        if let workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
        }
        shutdown()
    }

    // MARK: - 生命周期

    func start(config: AppConfig) {
        self.config = config
        registerAll()
        handleFrontmostChange(bundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
    }

    func reload(config: AppConfig) {
        self.config = config
        unregisterMain()
        unregisterFallback()
        removeTap()
        downgradeActive = false
        registerAll()
        handleFrontmostChange(bundleID: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
    }

    func shutdown() {
        unregisterMain()
        unregisterFallback()
        removeTap()
        if let handlerRef {
            RemoveEventHandler(handlerRef)
            self.handlerRef = nil
        }
    }

    // MARK: - 注册/注销

    private func registerAll() {
        guard let config, config.hotKeyEnabled else { return }
        registerMainIfNeeded(config: config)
        registerFallbackIfNeeded(config: config)
    }

    private func registerMainIfNeeded(config: AppConfig) {
        guard mainRef == nil, config.hotKeyEnabled else { return }
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: Self.signature, id: Self.mainID)
        let err = RegisterEventHotKey(config.hotKeyKeyCode, config.hotKeyModifiers, id, GetApplicationEventTarget(), 0, &ref)
        if err == noErr, let ref {
            mainRef = ref
        } else {
            let msg = "主热键 \(Self.describe(keyCode: config.hotKeyKeyCode, modifiers: config.hotKeyModifiers)) 注册失败（\(err)），可能已被其他应用占用"
            NSLog("[PromptPick] %@", msg)
            onHotkeyRegistrationFailed?(msg)
        }
    }

    private func registerFallbackIfNeeded(config: AppConfig) {
        guard fallbackRef == nil, config.hotKeyEnabled else { return }
        var ref: EventHotKeyRef?
        let id = EventHotKeyID(signature: Self.signature, id: Self.fallbackID)
        let err = RegisterEventHotKey(config.fallbackKeyCode, config.fallbackModifiers, id, GetApplicationEventTarget(), 0, &ref)
        if err == noErr, let ref {
            fallbackRef = ref
        } else {
            let msg = "备用热键 \(Self.describe(keyCode: config.fallbackKeyCode, modifiers: config.fallbackModifiers)) 注册失败（\(err)），可能已被其他应用占用"
            NSLog("[PromptPick] %@", msg)
            onHotkeyRegistrationFailed?(msg)
        }
    }

    private func unregisterMain() {
        if let mainRef {
            UnregisterEventHotKey(mainRef)
            self.mainRef = nil
        }
    }

    private func unregisterFallback() {
        if let fallbackRef {
            UnregisterEventHotKey(fallbackRef)
            self.fallbackRef = nil
        }
    }

    private func installEventHandlerIfNeeded() {
        guard handlerRef == nil else { return }
        var spec = EventTypeSpec(eventClass: UInt32(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let err = InstallEventHandler(
            GetApplicationEventTarget(),
            ppHotkeyEventHandler,
            1,
            &spec,
            Unmanaged.passUnretained(self).toOpaque(),
            &handlerRef
        )
        if err != noErr {
            NSLog("[PromptPick] InstallEventHandler 失败：%d", err)
        }
    }

    fileprivate func handleCarbonHotkey(id: UInt32) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if id == Self.mainID {
                self.onMainHotkey?()
            } else if id == Self.fallbackID {
                self.onFallbackHotkey?()
            }
        }
    }

    // MARK: - 终端降级

    private func handleFrontmostChange(bundleID: String?) {
        guard let config else { return }
        let isTerminal = bundleID.map { Self.terminalBundleIDs.contains($0) } ?? false
        let isIDE = bundleID.map { bid in
            Self.idePrefixes.contains { bid.hasPrefix($0) }
        } ?? false
        let shouldDowngrade = config.terminalDowngradeEnabled && (isTerminal || (config.ideDowngradeEnabled && isIDE))

        if shouldDowngrade == downgradeActive {
            // 状态未变时也要保证 tap 在位（例如启动时已授权、后补装）
            if shouldDowngrade { installTapIfNeeded() }
            return
        }
        downgradeActive = shouldDowngrade
        if shouldDowngrade {
            unregisterMain()
            installTapIfNeeded()
        } else {
            removeTap()
            registerMainIfNeeded(config: config)
        }
    }

    private func installTapIfNeeded() {
        guard tapPort == nil else { return }
        guard AXIsProcessTrusted() else {
            NSLog("[PromptPick] 未授权辅助功能，终端降级仅备用热键可用")
            return
        }
        let mask: CGEventMask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: ppEventTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            NSLog("[PromptPick] CGEventTap 创建失败，终端降级仅备用热键可用")
            return
        }
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        tapPort = tap
        tapSource = source
    }

    private func removeTap() {
        if let tapPort {
            CGEvent.tapEnable(tap: tapPort, enable: false)
            if let tapSource {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes)
            }
            self.tapPort = nil
            self.tapSource = nil
        }
        tapLock.lock()
        firstPressAt = nil
        swallowKeyUp = false
        ctrlCIsDown = false
        longPressGeneration += 1
        tapLock.unlock()
    }

    /// 返回 nil 表示事件被消费；返回原事件表示放行。
    fileprivate func handleTap(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tapPort { CGEvent.tapEnable(tap: tapPort, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard type == .keyDown || type == .keyUp else { return Unmanaged.passUnretained(event) }

        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        let isCtrlC = keyCode == 8 && event.flags.contains(.maskControl)
            && !event.flags.contains(.maskCommand) && !event.flags.contains(.maskAlternate)

        if !isCtrlC {
            if type == .keyDown {
                tapLock.lock()
                firstPressAt = nil
                swallowKeyUp = false
                ctrlCIsDown = false
                longPressGeneration += 1
                tapLock.unlock()
            }
            return Unmanaged.passUnretained(event)
        }

        if type == .keyUp {
            tapLock.lock()
            let swallow = swallowKeyUp
            ctrlCIsDown = false
            if !swallow { longPressGeneration += 1 }
            if swallow { swallowKeyUp = false; firstPressAt = nil }
            tapLock.unlock()
            return swallow ? nil : Unmanaged.passUnretained(event)
        }

        // keyDown 的 Ctrl+C
        let now = Date()
        tapLock.lock()
        let first = firstPressAt
        if let first, now.timeIntervalSince(first) <= 0.5 {
            firstPressAt = nil
            swallowKeyUp = true
            ctrlCIsDown = true
            longPressGeneration += 1
            tapLock.unlock()
            DispatchQueue.main.async { [weak self] in self?.onMainHotkey?() }
            return nil
        }
        firstPressAt = now
        ctrlCIsDown = true
        longPressGeneration += 1
        let gen = longPressGeneration
        tapLock.unlock()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self else { return }
            self.tapLock.lock()
            let valid = self.ctrlCIsDown && self.longPressGeneration == gen
            if valid {
                self.firstPressAt = nil
                self.swallowKeyUp = true
            }
            self.tapLock.unlock()
            if valid { self.onMainHotkey?() }
        }
        return Unmanaged.passUnretained(event)
    }

    // MARK: - 文案

    static func describe(keyCode: UInt32, modifiers: UInt32) -> String {
        var prefix = ""
        if modifiers & UInt32(controlKey) != 0 { prefix += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { prefix += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { prefix += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { prefix += "⌘" }
        return prefix + keyName(for: keyCode)
    }

    static func keyName(for keyCode: UInt32) -> String {
        let map: [UInt32: String] = [
            0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
            11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T",
            18: "1", 19: "2", 20: "3", 21: "4", 23: "5", 22: "6", 26: "7", 28: "8", 25: "9", 29: "0",
            31: "O", 32: "U", 34: "I", 35: "P", 37: "L", 38: "J", 40: "K", 39: ":", 41: ";",
            43: "+", 44: "/", 45: "N", 46: "M", 47: ".", 48: "Tab", 49: "␣", 50: "`",
            51: "⌫", 53: "Esc", 36: "↩", 76: "↩",
        ]
        return map[keyCode] ?? "键\(keyCode)"
    }
}

private let ppHotkeyEventHandler: EventHandlerUPP = { _, event, userData in
    guard let event, let userData else { return noErr }
    var hotKeyID = EventHotKeyID()
    let err = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotKeyID
    )
    guard err == noErr else { return err }
    let manager = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
    manager.handleCarbonHotkey(id: hotKeyID.id)
    return noErr
}

private let ppEventTapCallback: CGEventTapCallBack = { _, type, event, refcon in
    guard let refcon else { return Unmanaged.passUnretained(event) }
    let manager = Unmanaged<HotkeyManager>.fromOpaque(refcon).takeUnretainedValue()
    return manager.handleTap(type: type, event: event)
}
