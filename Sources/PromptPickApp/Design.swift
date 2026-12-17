import SwiftUI
import AppKit

public enum PPTheme {
    public static let accent = Color(red: 10.0 / 255.0, green: 132.0 / 255.0, blue: 255.0 / 255.0)
    public static let accentSoft = Color(red: 10.0 / 255.0, green: 132.0 / 255.0, blue: 255.0 / 255.0).opacity(0.11)
    public static let panelCorner: CGFloat = 18
    public static let hairline = Color.primary.opacity(0.09)
    public static let secondaryText = Color.primary.opacity(0.58)
    public static let tertiaryText = Color.primary.opacity(0.40)
    /// 统一的危险/删除色（与面板的蓝灰液态玻璃风格协调的克制砖红，不用高饱和红）。
    public static let danger = Color(red: 0.78, green: 0.27, blue: 0.20)
}

/// macOS 14–15 的毛玻璃回退；macOS 26 由原生 Liquid Glass 接管。
public struct VisualEffectBackground: NSViewRepresentable {
    public var material: NSVisualEffectView.Material
    public var blendingMode: NSVisualEffectView.BlendingMode

    public init(material: NSVisualEffectView.Material = .hudWindow, blendingMode: NSVisualEffectView.BlendingMode = .behindWindow) {
        self.material = material
        self.blendingMode = blendingMode
    }

    public func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        return view
    }

    public func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
    }
}

public struct PPGlassBackground: View {
    public var cornerRadius: CGFloat

    public init(cornerRadius: CGFloat = PPTheme.panelCorner) {
        self.cornerRadius = cornerRadius
    }

    public var body: some View {
        ZStack {
            VisualEffectBackground(material: .hudWindow, blendingMode: .behindWindow)
            LinearGradient(
                colors: [Color.white.opacity(0.30), Color.white.opacity(0.05)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.45), lineWidth: 0.5)
        )
    }
}

public struct PPGlassSurfaceModifier: ViewModifier {
    public var cornerRadius: CGFloat

    @ViewBuilder
    public func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
        } else {
            content.background(PPGlassBackground(cornerRadius: cornerRadius))
        }
    }
}

public extension View {
    func ppGlassSurface(cornerRadius: CGFloat = PPTheme.panelCorner) -> some View {
        modifier(PPGlassSurfaceModifier(cornerRadius: cornerRadius))
    }
}

public struct PPKeyCap: View {
    public let text: String

    public init(_ text: String) {
        self.text = text
    }

    public var body: some View {
        Text(text)
            .font(PPFont.caption)
            .foregroundStyle(Color.primary.opacity(0.72))
            .padding(.horizontal, 5)
            .padding(.vertical, 2.5)
            .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.primary.opacity(0.055)))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color.primary.opacity(0.11), lineWidth: 0.5))
    }
}

/// 统一字号层级；所有页面只使用这 7 档，避免字号杂乱。
public enum PPFont {
    /// 20 — 面板右侧 Prompt 标题、页面主标题
    public static let display = Font.system(size: 20, weight: .semibold)
    /// 17 — 区块/页面标题、引导标题
    public static let title = Font.system(size: 17, weight: .semibold)
    /// 15 — 卡片标题、设置分组标题
    public static let heading = Font.system(size: 15, weight: .semibold)
    /// 13 semibold — 列表分组标题（置顶/最近使用/其余）、表单标签
    public static let subheading = Font.system(size: 13, weight: .semibold)
    /// 13 — 正文、输入框、列表行、按钮
    public static let body = Font.system(size: 13, weight: .regular)
    /// 16 — 面板顶部搜索框
    public static let search = Font.system(size: 16, weight: .regular)
    /// 14 — 编辑表单输入框
    public static let input = Font.system(size: 14, weight: .regular)
    /// 12 — 描述、次要信息
    public static let small = Font.system(size: 12, weight: .regular)
    /// 11 — 键帽、眉题、极次要
    public static let caption = Font.system(size: 11, weight: .regular)
    /// 12 mono — 变量、快捷键
    public static let mono = Font.system(size: 12, weight: .regular, design: .monospaced)
}

/// 可点击元素悬停变小手。加在 Button label / onTapGesture 视图上。
public struct PPPointerModifier: ViewModifier {
    @State private var hovering = false

    public func body(content: Content) -> some View {
        content
            .onHover { inside in
                if inside && !hovering {
                    hovering = true
                    NSCursor.pointingHand.push()
                } else if !inside && hovering {
                    hovering = false
                    NSCursor.pop()
                }
            }
            .onDisappear {
                if hovering {
                    hovering = false
                    NSCursor.pop()
                }
            }
    }
}

public extension View {
    func ppPointer() -> some View {
        modifier(PPPointerModifier())
    }
}
