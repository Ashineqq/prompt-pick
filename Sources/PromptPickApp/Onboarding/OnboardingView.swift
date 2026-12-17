import AppKit
import ApplicationServices
import SwiftUI

struct OnboardingView: View {
    @ObservedObject var model: AppModel
    let onFinish: () -> Void

    @State private var step = 0
    @State private var axTrusted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                ForEach(0..<3, id: \.self) { index in
                    Circle()
                        .fill(index <= step ? PPTheme.accent : Color.primary.opacity(0.15))
                        .frame(width: 7, height: 7)
                }
                Spacer()
            }
            .padding(.bottom, 22)

            Group {
                switch step {
                case 0: welcomeStep
                case 1: permissionStep
                default: tryStep
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .padding(28)
        .frame(minWidth: 560, minHeight: 440)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { refreshAccessibility() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshAccessibility()
        }
    }

    private var welcomeStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("把 Prompt 放在手边")
                .font(PPFont.title)
            Text("PromptPick 常驻菜单栏，按 ⌃C 随时呼出面板，搜索后回车复制，粘贴进当前 App 后自己填变量。所有数据只存本机，不联网、不上传。")
                .font(PPFont.body)
                .foregroundStyle(PPTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            HStack {
                Button("跳过") { onFinish() }
                    .font(PPFont.body)
                    .frame(height: 32)
                    .ppPointer()
                    .foregroundStyle(PPTheme.secondaryText)
                Spacer()
                Button("继续") { step = 1 }
                    .font(PPFont.body)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .frame(height: 32)
                    .ppPointer()
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private var permissionStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("可选：终端双击呼出")
                .font(PPFont.title)
            Text("辅助功能仅用于终端里双击/长按 ⌃C 呼出面板。不授权也能正常搜索、回车复制。")
                .font(PPFont.body)
                .foregroundStyle(PPTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Image(systemName: axTrusted ? "checkmark.circle.fill" : "exclamationmark.circle")
                    .font(PPFont.body)
                    .foregroundStyle(axTrusted ? Color.green : Color.orange)
                Text(axTrusted ? "已授权" : "未授权")
                    .font(PPFont.body)
            }
            .frame(minHeight: 32)

            Spacer()
            HStack {
                Button("跳过授权") { step = 2 }
                    .font(PPFont.body)
                    .frame(height: 32)
                    .ppPointer()
                    .foregroundStyle(PPTheme.secondaryText)
                Spacer()
                if axTrusted {
                    Button("继续") { step = 2 }
                        .font(PPFont.body)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .frame(height: 32)
                        .ppPointer()
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("打开系统设置授权") { openAccessibilitySettings() }
                        .font(PPFont.body)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.large)
                        .frame(height: 32)
                        .ppPointer()
                }
            }
        }
    }

    private var tryStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("试一试")
                .font(PPFont.title)
            Text("现在就可以按 ⌃C 呼出面板（终端里可用备用键 ⌃`）。也可以先建第一条自己的 Prompt，或导入已有备份。")
                .font(PPFont.body)
                .foregroundStyle(PPTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 10) {
                Button("新建第一条 Prompt") {
                    NotificationCenter.default.post(
                        name: Notification.Name("PromptPickOpenMainWindow"),
                        object: nil
                    )
                    onFinish()
                }
                .font(PPFont.body)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .frame(height: 32)
                .ppPointer()

                HStack(spacing: 10) {
                    Button("导入 JSON…") {
                        ImportExportHelper.importLibrary(model: model)
                        onFinish()
                    }
                    .font(PPFont.body)
                    .frame(height: 32)
                    .ppPointer()
                    Button("稍后再说") { onFinish() }
                        .font(PPFont.body)
                        .frame(height: 32)
                        .ppPointer()
                        .foregroundStyle(PPTheme.secondaryText)
                }
            }

            Spacer()
        }
    }

    private func refreshAccessibility() {
        axTrusted = AXIsProcessTrusted()
    }

    private func openAccessibilitySettings() {
        _ = AXIsProcessTrustedWithOptions(
            [kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary
        )
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        refreshAccessibility()
    }
}
