import PromptPickCore
import SwiftUI

/// 面板内统一样式按钮：高 32、圆角 8、图标 13 medium；neutral 灰底（hover 加深），
/// active 为 accentSoft + accent 字，isPrimary 为 accent 实心（仅保存等主动作）。
private struct ToolbarButton: View {
    var icon: String?
    var title: String?
    var active: Bool = false
    var isPrimary: Bool = false
    var isDanger: Bool = false
    var iconOnly: Bool = false
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 13, weight: .medium))
                }
                if let title {
                    Text(title).font(PPFont.small)
                }
            }
            .foregroundStyle(foreground)
            .padding(.horizontal, iconOnly ? 0 : 10)
            .frame(width: iconOnly ? 32 : nil, height: 32)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(background))
            .contentShape(Rectangle())
            .ppPointer()
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }

    private var background: Color {
        if isPrimary { return hovering ? PPTheme.accent.opacity(0.88) : PPTheme.accent }
        if isDanger { return hovering ? PPTheme.danger.opacity(0.18) : PPTheme.danger.opacity(0.10) }
        if active { return hovering ? PPTheme.accent.opacity(0.18) : PPTheme.accentSoft }
        return hovering ? Color.primary.opacity(0.10) : Color.primary.opacity(0.06)
    }

    private var foreground: Color {
        if isPrimary { return .white }
        if isDanger { return PPTheme.danger }
        if active { return PPTheme.accent }
        return PPTheme.secondaryText
    }
}

struct PanelView: View {
    @ObservedObject var viewModel: PanelViewModel
    @ObservedObject var model: AppModel

    @FocusState private var searchFocused: Bool
    @FocusState private var editorTitleFocused: Bool
    @FocusState private var categoryFieldFocused: Bool

    @State private var hoveredRowID: UUID?
    @State private var hoveredPinID: UUID?
    @State private var dropTargetRowID: UUID?
    @State private var creatingCategory = false
    @State private var newCategoryName = ""
    @State private var renamingCategoryID: UUID?
    @State private var renameText = ""
    @State private var dropTargetCategoryID: UUID?

    var body: some View {
        Group {
            if let tab = viewModel.settingsTab {
                settingsView(tab: tab)
            } else {
                mainView
            }
        }
        .frame(width: 820, height: 548)
        .ignoresSafeArea()
        .ppGlassSurface(cornerRadius: 18)
        .overlay(alignment: .bottom) {
            VStack(spacing: 8) {
                if let pending = viewModel.pendingDeleteCategory {
                    let count = viewModel.promptCount(inCategory: pending.id)
                    confirmCard(
                        message: "删除分类「\(pending.name)」？其中 \(count) 条 Prompt 会移到未分类，不会被删除。",
                        confirmTitle: "删除",
                        isDestructive: true,
                        onConfirm: { viewModel.deleteCategoryFromBar(id: pending.id) },
                        onCancel: { viewModel.pendingDeleteCategory = nil }
                    )
                }
                if viewModel.confirmDeletePrompt {
                    confirmCard(
                        message: "删除这条 Prompt？此操作无法撤销。",
                        confirmTitle: "删除",
                        isDestructive: true,
                        onConfirm: { viewModel.deleteEditingPrompt() },
                        onCancel: { viewModel.confirmDeletePrompt = false }
                    )
                }
                if viewModel.confirmDiscardEditor {
                    confirmCard(
                        message: "有没保存的改动，放弃这条吗？",
                        confirmTitle: "放弃",
                        isDestructive: true,
                        onConfirm: { viewModel.discardEditor() },
                        onCancel: {
                            viewModel.confirmDiscardEditor = false
                            viewModel.pendingSelectPromptID = nil
                        }
                    )
                }
                if let toast = viewModel.toast {
                    toastPill(toast)
                }
            }
            .padding(.bottom, 44)
        }
        .onChange(of: viewModel.focusToken) { _, _ in
            if viewModel.editor == nil && viewModel.settingsTab == nil {
                searchFocused = true
            }
        }
        .onChange(of: viewModel.editorToken) { _, _ in
            editorTitleFocused = true
        }
        .onAppear {
            searchFocused = true
        }
    }

    private func toastPill(_ toast: String) -> some View {
        Text(toast)
            .font(PPFont.small)
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.86)))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.5)
            )
            .shadow(color: Color.black.opacity(0.10), radius: 6, y: 2)
            .transition(.opacity)
    }

    /// 统一确认卡：浅色玻璃底 + 细边 + 轻阴影；取消 neutral，确认 accent / danger。
    private func confirmCard(
        message: String,
        confirmTitle: String,
        isDestructive: Bool,
        onConfirm: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            Text(message)
                .font(PPFont.small)
                .foregroundStyle(Color.primary)
                .fixedSize(horizontal: false, vertical: true)
            Button(action: onCancel) {
                Text("取消")
                    .font(PPFont.small)
                    .foregroundStyle(Color.primary)
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(0.06)))
                    .contentShape(Rectangle())
                    .ppPointer()
            }
            .buttonStyle(.plain)
            Button(action: onConfirm) {
                Text(confirmTitle)
                    .font(PPFont.small)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isDestructive ? PPTheme.danger : PPTheme.accent))
                    .contentShape(Rectangle())
                    .ppPointer()
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.regularMaterial))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5)
        )
        .shadow(color: Color.black.opacity(0.10), radius: 8, y: 2)
        .frame(maxWidth: 560)
    }

    // MARK: - 主视图（搜索/列表）

    private var mainView: some View {
        VStack(spacing: 0) {
            searchBar
            categoryBar
            Divider().opacity(0.6)
            HStack(spacing: 0) {
                leftColumn
                    .frame(width: 320)
                Divider().opacity(0.6)
                rightColumn
                    .frame(maxWidth: .infinity)
            }
            .frame(maxHeight: .infinity)
            bottomBar
        }
    }

    // MARK: - 搜索栏

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(PPTheme.secondaryText)
            VStack(alignment: .leading, spacing: 2) {
                TextField("搜名称、描述、正文", text: $viewModel.query)
                    .textFieldStyle(.plain)
                    .font(PPFont.search)
                    .foregroundStyle(Color.primary.opacity(0.88))
                    .focused($searchFocused)
                if let hint = viewModel.hintMessage {
                    Text(hint)
                        .font(PPFont.caption)
                        .foregroundStyle(.orange)
                }
            }
            Spacer()
            aiButton
            newButton
            settingsButton
        }
        .padding(.horizontal, 14)
        .frame(height: 60)
    }

    private var aiButton: some View {
        let isAI = viewModel.mode == .ai
        let active = isAI || !viewModel.trimmedQuery.isEmpty
        return ToolbarButton(
            icon: "sparkles",
            title: isAI ? "退出 AI" : "AI 推荐",
            active: active
        ) {
            if isAI {
                viewModel.exitAI()
            } else {
                viewModel.triggerAI()
            }
        }
        .help(isAI ? "Tab 退出 AI 推荐" : "Tab · AI 推荐")
        .accessibilityLabel(isAI ? "退出 AI 推荐" : "AI 推荐")
    }

    private var newButton: some View {
        ToolbarButton(icon: "plus", title: "新建") {
            viewModel.startNewPrompt()
        }
        .help("新建 Prompt ⌘N")
        .accessibilityLabel("新建 Prompt")
    }

    private var settingsButton: some View {
        ToolbarButton(icon: "gearshape", iconOnly: true) {
            viewModel.openSettings(.general)
        }
        .help("设置 ⌘,")
        .accessibilityLabel("设置")
    }

    // MARK: - 分类条（全部 + 可拖拽用户分类 + 新建）

    private var categoryBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                allCategoryChip
                ForEach(model.categories) { category in
                    categoryChip(category)
                }
                plusCategoryButton
                if creatingCategory {
                    categoryInputField(
                        placeholder: "分类名",
                        text: $newCategoryName,
                        onCommit: commitCreateCategory,
                        onCancel: cancelCreateCategory
                    )
                    .frame(width: 120)
                }
            }
            .padding(.horizontal, 12)
        }
        .frame(height: 38)
    }

    private var allCategoryChip: some View {
        let selected = viewModel.selectedCategoryID == nil
        return Text("全部")
            .font(PPFont.small)
            .foregroundStyle(selected ? PPTheme.accent : PPTheme.secondaryText)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(selected ? PPTheme.accentSoft : Color.clear))
            .contentShape(Rectangle())
            .onTapGesture { viewModel.selectCategory(nil) }
            .accessibilityAddTraits(.isButton)
            .ppPointer()
            .help("全部 Prompt")
    }

    private func categoryChip(_ category: PromptCategory) -> some View {
        Group {
            if renamingCategoryID == category.id {
                categoryInputField(
                    placeholder: "分类名",
                    text: $renameText,
                    onCommit: { commitRenameCategory(id: category.id) },
                    onCancel: cancelRenameCategory
                )
                .frame(width: 110)
            } else {
                let selected = viewModel.selectedCategoryID == category.id
                let isDropTarget = dropTargetCategoryID == category.id
                Text(category.name)
                    .font(PPFont.small)
                    .foregroundStyle(selected ? PPTheme.accent : PPTheme.secondaryText)
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(selected ? PPTheme.accentSoft : Color.clear))
                    .overlay(alignment: .leading) {
                        if isDropTarget {
                            Rectangle()
                                .fill(PPTheme.accent)
                                .frame(width: 2)
                                .padding(.vertical, 2)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { viewModel.selectCategory(category.id) }
                    .accessibilityAddTraits(.isButton)
                    .ppPointer()
                    .contextMenu {
                        Button("重命名") { startRenameCategory(category) }
                        Button("删除…", role: .destructive) { viewModel.pendingDeleteCategory = category }
                    }
                    .draggable(category.id.uuidString) {
                        Text(category.name)
                            .font(PPFont.small)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(PPTheme.accentSoft))
                    }
                    .dropDestination(for: String.self) { items, _ in
                        guard let raw = items.first, let draggedID = UUID(uuidString: raw) else { return false }
                        viewModel.reorderCategory(draggedID: draggedID, before: category.id)
                        dropTargetCategoryID = nil
                        return true
                    } isTargeted: { targeted in
                        dropTargetCategoryID = targeted ? category.id : nil
                    }
            }
        }
    }

    private var plusCategoryButton: some View {
        ToolbarButton(icon: "plus", iconOnly: true) {
            startCreateCategory()
        }
        .help("新建分类")
        .accessibilityLabel("新建分类")
    }

    private func categoryInputField(
        placeholder: String,
        text: Binding<String>,
        onCommit: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) -> some View {
        TextField(placeholder, text: text)
            .textFieldStyle(.roundedBorder)
            .font(PPFont.small)
            .frame(height: 30)
            .focused($categoryFieldFocused)
            .onSubmit(onCommit)
            .onExitCommand(perform: onCancel)
    }

    private func syncCategoryInputFlag() {
        viewModel.isCategoryInputActive = creatingCategory || renamingCategoryID != nil
    }

    private func startCreateCategory() {
        newCategoryName = ""
        creatingCategory = true
        syncCategoryInputFlag()
        DispatchQueue.main.async { categoryFieldFocused = true }
    }

    private func cancelCreateCategory() {
        creatingCategory = false
        newCategoryName = ""
        syncCategoryInputFlag()
    }

    private func commitCreateCategory() {
        if viewModel.createCategoryFromBar(name: newCategoryName) {
            cancelCreateCategory()
        }
    }

    private func startRenameCategory(_ category: PromptCategory) {
        renameText = category.name
        renamingCategoryID = category.id
        syncCategoryInputFlag()
        DispatchQueue.main.async { categoryFieldFocused = true }
    }

    private func cancelRenameCategory() {
        renamingCategoryID = nil
        renameText = ""
        syncCategoryInputFlag()
    }

    private func commitRenameCategory(id: UUID) {
        if viewModel.renameCategoryFromBar(id: id, name: renameText) {
            cancelRenameCategory()
        }
    }

    // MARK: - 左栏

    private var leftColumn: some View {
        Group {
            if viewModel.mode == .ai {
                aiLeftColumn
            } else {
                browseLeftColumn
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var browseLeftColumn: some View {
        Group {
            if viewModel.isLibraryEmpty {
                emptyLibraryView
            } else if viewModel.browseSections.isEmpty {
                VStack(spacing: 10) {
                    Text("没有找到匹配的 Prompt")
                        .font(PPFont.body)
                    if !viewModel.trimmedQuery.isEmpty {
                        HStack(spacing: 12) {
                            accentTextButton("让 AI 按场景找", icon: "sparkles") { viewModel.triggerAI() }
                            accentTextButton("新建 Prompt", icon: "plus") { viewModel.startNewPrompt() }
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            ForEach(viewModel.browseSections) { section in
                                if let title = section.title {
                                    Text(title)
                                        .font(PPFont.subheading)
                                        .foregroundStyle(PPTheme.secondaryText)
                                        .padding(.horizontal, 10)
                                        .padding(.top, section.id == viewModel.browseSections.first?.id ? 10 : 16)
                                        .padding(.bottom, 5)
                                }
                                ForEach(section.prompts) { prompt in
                                    browseRow(prompt, sectionID: section.id)
                                }
                            }
                        }
                        .padding(.vertical, 8)
                        .padding(.horizontal, 6)
                    }
                    .onChange(of: viewModel.selectedPromptID) { _, newID in
                        if let newID {
                            withAnimation(.easeOut(duration: 0.12)) {
                                proxy.scrollTo(newID, anchor: .center)
                            }
                        }
                    }
                }
            }
        }
    }

    /// 行底色只认 selectedPromptID 一个来源（手势点击，不走 Button 焦点高亮）。
    private func rowBackgroundColor(id: UUID) -> Color {
        if viewModel.selectedPromptID == id {
            return PPTheme.accent.opacity(0.11)
        }
        return hoveredRowID == id ? Color.primary.opacity(0.04) : Color.clear
    }

    private func browseRow(_ prompt: Prompt, sectionID: String) -> some View {
        let selected = viewModel.selectedPromptID == prompt.id
        let isDropTarget = dropTargetRowID == prompt.id
        let content = HStack(spacing: 4) {
            Text(prompt.title)
                .font(selected ? PPFont.subheading : PPFont.body)
                .lineLimit(1)
                .foregroundStyle(Color.primary)
            Spacer(minLength: 4)
            if prompt.categoryID != nil {
                Text(viewModel.categoryName(for: prompt))
                    .font(PPFont.small)
                    .foregroundStyle(PPTheme.secondaryText)
                    .lineLimit(1)
            }
            pinButton(prompt)
        }
        .padding(.horizontal, 8)
        .frame(height: 34)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(rowBackgroundColor(id: prompt.id)))
        .overlay(alignment: .top) {
            if isDropTarget {
                Rectangle()
                    .fill(PPTheme.accent)
                    .frame(height: 2)
                    .padding(.horizontal, 6)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { viewModel.select(id: prompt.id) }
        .onHover { hovering in
            hoveredRowID = hovering ? prompt.id : (hoveredRowID == prompt.id ? nil : hoveredRowID)
        }
        .accessibilityAddTraits(.isButton)
        .ppPointer()

        let draggableRow = sectionID == "pinned" || sectionID == "rest"
        return Group {
            if draggableRow {
                content
                    .draggable(prompt.id.uuidString) {
                        Text(prompt.title)
                            .font(PPFont.body)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(PPTheme.accentSoft))
                    }
                    .dropDestination(for: String.self) { items, _ in
                        guard let raw = items.first, let draggedID = UUID(uuidString: raw) else { return false }
                        viewModel.reorderPrompt(draggedID: draggedID, before: prompt.id, inSectionID: sectionID)
                        dropTargetRowID = nil
                        return true
                    } isTargeted: { targeted in
                        dropTargetRowID = targeted ? prompt.id : nil
                    }
            } else {
                content
            }
        }
        .id(prompt.id)
    }

    /// 行内置顶图标：放在行最右并固定列宽，所有行右对齐；已置顶只把图标变蓝（无彩色底/边框），未置顶 secondary。
    private func pinButton(_ prompt: Prompt) -> some View {
        let pinned = prompt.pinned
        return Image(systemName: pinned ? "pin.fill" : "pin")
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(pinned ? PPTheme.accent : PPTheme.secondaryText)
            .frame(width: 28, height: 28)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(hoveredPinID == prompt.id ? Color.primary.opacity(0.07) : Color.clear))
            .contentShape(Rectangle())
            .onTapGesture { viewModel.togglePin(id: prompt.id) }
            .onHover { hovering in
                hoveredPinID = hovering ? prompt.id : (hoveredPinID == prompt.id ? nil : hoveredPinID)
            }
            .ppPointer()
            .help(pinned ? "取消置顶" : "置顶")
            .accessibilityLabel(pinned ? "取消置顶" : "置顶")
    }

    private var emptyLibraryView: some View {
        VStack(spacing: 10) {
            Text("库里还没有 Prompt")
                .font(PPFont.subheading)
            Text("新建第一条，或导入已有的库")
                .font(PPFont.small)
                .foregroundStyle(PPTheme.secondaryText)
            accentTextButton("新建 Prompt", icon: "plus") { viewModel.startNewPrompt() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(16)
    }

    // MARK: - AI 左栏

    private var aiLeftColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(aiHeaderText)
                .font(PPFont.subheading)
                .foregroundStyle(PPTheme.accent)
            switch viewModel.aiState {
            case .loading:
                HStack(spacing: 8) {
                    ProgressView().scaleEffect(0.7)
                    Text("AI 正在翻你的 Prompt 库…")
                        .font(PPFont.small)
                        .foregroundStyle(PPTheme.secondaryText)
                }
                Spacer()
            case .unconfigured:
                VStack(alignment: .leading, spacing: 8) {
                    Text("配置 AI 推荐")
                        .font(PPFont.subheading)
                    Text("填好模型服务的地址和 API Key 后，就能按场景推荐最合适的 Prompt。Key 只存在本机。")
                        .font(PPFont.small)
                        .foregroundStyle(PPTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    accentTextButton("打开设置", icon: "gearshape") { viewModel.openSettings(.ai) }
                }
                Spacer()
            case .error(let message):
                VStack(alignment: .leading, spacing: 8) {
                    Text("AI 推荐没成功")
                        .font(PPFont.subheading)
                    Text(message)
                        .font(PPFont.small)
                        .foregroundStyle(PPTheme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 12) {
                        accentTextButton("重试", icon: "arrow.clockwise") { viewModel.retryAI() }
                        accentTextButton("改用关键词搜索", icon: "magnifyingglass") { viewModel.exitAI() }
                    }
                }
                Spacer()
            case .empty:
                VStack(alignment: .leading, spacing: 8) {
                    Text("AI 觉得库里没有合适的 Prompt")
                        .font(PPFont.subheading)
                    Text("换个说法再试，或新建一条。")
                        .font(PPFont.small)
                        .foregroundStyle(PPTheme.secondaryText)
                    accentTextButton("新建 Prompt", icon: "plus") {
                        viewModel.startNewPrompt(prefillDescription: viewModel.aiQuery)
                    }
                }
                Spacer()
            case .results(let cards):
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(cards.enumerated()), id: \.element.id) { index, card in
                            aiRow(card, number: index + 1)
                        }
                        if viewModel.searchHitCount > 0 {
                            Text("其他搜索结果（\(viewModel.searchHitCount) 条）")
                                .font(PPFont.caption)
                                .foregroundStyle(PPTheme.tertiaryText)
                                .padding(.horizontal, 8)
                                .padding(.top, 6)
                        }
                    }
                }
            case .idle:
                Spacer()
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(12)
    }

    private func accentTextButton(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        ToolbarButton(icon: icon, title: title, action: action)
    }

    private var aiHeaderText: String {
        let n = model.prompts.count
        if n > 200 {
            return "AI 推荐 · 已在 \(n) 条中筛选"
        }
        return "AI 推荐 · 基于 \(n) 条 Prompt"
    }

    private func aiRow(_ card: AIRecCard, number: Int) -> some View {
        let selected = viewModel.selectedPromptID == card.prompt.id
        return HStack(alignment: .top, spacing: 8) {
            Text("\(number)")
                .font(PPFont.caption)
                .foregroundStyle(.white)
                .frame(width: 18, height: 18)
                .background(Circle().fill(PPTheme.accent))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(card.prompt.title)
                        .font(selected ? PPFont.subheading : PPFont.body)
                        .lineLimit(1)
                        .foregroundStyle(Color.primary)
                    Spacer(minLength: 4)
                    pinButton(card.prompt)
                }
                Text(card.reason)
                    .font(PPFont.small)
                    .foregroundStyle(PPTheme.secondaryText)
                    .lineLimit(2)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(minHeight: 34)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(rowBackgroundColor(id: card.prompt.id)))
        .contentShape(Rectangle())
        .onTapGesture { viewModel.select(id: card.prompt.id) }
        .onHover { hovering in
            hoveredRowID = hovering ? card.prompt.id : (hoveredRowID == card.prompt.id ? nil : hoveredRowID)
        }
        .accessibilityAddTraits(.isButton)
        .ppPointer()
        .id(card.prompt.id)
    }

    // MARK: - 右栏

    private var rightColumn: some View {
        Group {
            if viewModel.editor != nil {
                editorColumn
            } else if let prompt = viewModel.selectedPrompt {
                previewColumn(prompt)
            } else {
                emptyPreview
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyPreview: some View {
        VStack(spacing: 10) {
            if viewModel.isLibraryEmpty {
                Text("库里还没有 Prompt")
                    .font(PPFont.heading)
                accentTextButton("新建 Prompt", icon: "plus") { viewModel.startNewPrompt() }
            } else {
                Text("没有找到匹配的 Prompt")
                    .font(PPFont.heading)
                HStack(spacing: 12) {
                    if !viewModel.trimmedQuery.isEmpty {
                        accentTextButton("让 AI 按场景找", icon: "sparkles") { viewModel.triggerAI() }
                    }
                    accentTextButton("新建 Prompt", icon: "plus") { viewModel.startNewPrompt() }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(20)
    }

    private func previewColumn(_ prompt: Prompt) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if viewModel.mode == .ai, let reason = viewModel.aiReason(for: prompt.id) {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(PPTheme.accent)
                    Text(reason)
                        .font(PPFont.small)
                        .foregroundStyle(Color.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(PPTheme.accentSoft))
            }

            HStack(spacing: 8) {
                Text(prompt.title)
                    .font(PPFont.display)
                    .lineLimit(1)
                    .foregroundStyle(Color.primary)
                Spacer()
                editButton(prompt)
            }

            if !prompt.description.isEmpty {
                Text(prompt.description)
                    .font(PPFont.body)
                    .foregroundStyle(PPTheme.secondaryText)
                    .lineLimit(2)
            }

            Divider().opacity(0.6)

            ScrollView {
                Text(highlightedBody(prompt.body))
                    .font(PPFont.body)
                    .lineSpacing(5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func editButton(_ prompt: Prompt) -> some View {
        ToolbarButton(icon: "pencil", title: "编辑") {
            viewModel.startEdit(promptID: prompt.id)
        }
        .help("编辑 ⌘E")
        .accessibilityLabel("编辑")
    }

    /// 仅视觉高亮 {{变量}}（浅蓝底 + accent 字 + 等宽 12pt），不解析、不填空；复制仍是原文。
    private func highlightedBody(_ body: String) -> AttributedString {
        var result = AttributedString()
        guard let regex = try? NSRegularExpression(pattern: #"\{\{([^{}:]+)(?::([^}]*))?\}\}"#) else {
            return AttributedString(body)
        }
        let ns = body as NSString
        var cursor = 0
        for match in regex.matches(in: body, range: NSRange(location: 0, length: ns.length)) {
            if match.range.location > cursor {
                result += AttributedString(ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor)))
            }
            var token = AttributedString(ns.substring(with: match.range))
            token.font = PPFont.mono
            token.foregroundColor = PPTheme.accent
            token.backgroundColor = PPTheme.accentSoft
            result += token
            cursor = match.range.location + match.range.length
        }
        if cursor < ns.length {
            result += AttributedString(ns.substring(from: cursor))
        }
        return result
    }

    // MARK: - 内联新建/编辑

    // MARK: - 右栏内联新建/编辑（搜索栏与左列表保持不动，只换右栏）

    private var editorColumn: some View {
        let isNew = viewModel.editor?.isNew ?? true
        let pinned = viewModel.editor?.pinned ?? false
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text(isNew ? "新建 Prompt" : "编辑 Prompt")
                    .font(PPFont.heading)
                Spacer()
                Button {
                    viewModel.editor?.pinned = !pinned
                } label: {
                    Image(systemName: pinned ? "pin.fill" : "pin")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(pinned ? PPTheme.accent : PPTheme.secondaryText)
                        .frame(width: 32, height: 32)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(0.06)))
                        .contentShape(Rectangle())
                        .ppPointer()
                }
                .buttonStyle(.plain)
                .help(pinned ? "取消置顶" : "置顶")
                .accessibilityLabel("置顶")
            }

            fieldLabel("名称")
            TextField("名称", text: editorTitleBinding)
                .textFieldStyle(.roundedBorder)
                .font(PPFont.input)
                .focused($editorTitleFocused)

            fieldLabel("描述")
            TextField("什么时候用，写一句就行（可空）", text: editorDescriptionBinding)
                .textFieldStyle(.roundedBorder)
                .font(PPFont.input)

            HStack(spacing: 16) {
                Picker("分类", selection: editorCategoryBinding) {
                    Text("未分类").tag(UUID?.none)
                    ForEach(model.categories) { category in
                        Text(category.name).tag(Optional(category.id))
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .frame(width: 170, alignment: .leading)
                Toggle("置顶", isOn: editorPinnedBinding)
                    .toggleStyle(.switch)
                    .font(PPFont.small)
                Spacer()
            }

            fieldLabel("正文")
            TextEditor(text: editorBodyBinding)
                .font(PPFont.body)
                .frame(minHeight: 120, maxHeight: .infinity)
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.5)
                )

            if let error = viewModel.editor?.errorMessage {
                Text(error)
                    .font(PPFont.small)
                    .foregroundStyle(PPTheme.danger)
            }

            HStack(spacing: 8) {
                ToolbarButton(title: "保存 ⌘S", isPrimary: true) {
                    viewModel.saveEditor()
                }
                .help("保存 ⌘S")
                ToolbarButton(icon: "xmark", title: "取消") {
                    viewModel.cancelEditor()
                }
                .help("取消 Esc")
                Spacer()
                if !isNew {
                    ToolbarButton(icon: "trash", title: "删除 Prompt…", isDanger: true) {
                        viewModel.confirmDeletePrompt = true
                    }
                    .help("删除 Prompt")
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    private func fieldLabel(_ text: String) -> some View {
        Text(text)
            .font(PPFont.caption)
            .foregroundStyle(PPTheme.secondaryText)
    }

    private func backButton(action: @escaping () -> Void) -> some View {
        ToolbarButton(icon: "chevron.left", title: "返回", action: action)
            .help("返回 Esc")
            .accessibilityLabel("返回")
    }

    private var editorTitleBinding: Binding<String> {
        Binding(
            get: { viewModel.editor?.title ?? "" },
            set: {
                viewModel.editor?.title = $0
                viewModel.editor?.errorMessage = nil
            }
        )
    }

    private var editorDescriptionBinding: Binding<String> {
        Binding(
            get: { viewModel.editor?.description ?? "" },
            set: {
                viewModel.editor?.description = $0
                viewModel.editor?.errorMessage = nil
            }
        )
    }

    private var editorBodyBinding: Binding<String> {
        Binding(
            get: { viewModel.editor?.body ?? "" },
            set: {
                viewModel.editor?.body = $0
                viewModel.editor?.errorMessage = nil
            }
        )
    }

    private var editorCategoryBinding: Binding<UUID?> {
        Binding(
            get: { viewModel.editor?.categoryID ?? nil },
            set: { viewModel.editor?.categoryID = $0 }
        )
    }

    private var editorPinnedBinding: Binding<Bool> {
        Binding(
            get: { viewModel.editor?.pinned ?? false },
            set: { viewModel.editor?.pinned = $0 }
        )
    }

    // MARK: - 设置（面板内嵌）

    private func settingsView(tab: SettingsTab) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                backButton { viewModel.closeSettings() }
                Text("设置")
                    .font(PPFont.heading)
                Spacer()
                Text("Esc 返回")
                    .font(PPFont.caption)
                    .foregroundStyle(PPTheme.tertiaryText)
            }
            .padding(.horizontal, 14)
            .frame(height: 48)
            Divider().opacity(0.6)
            SettingsContentView(model: model, initialTab: tab)
                .id(tab)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - 底栏

    private var bottomBar: some View {
        HStack(spacing: 6) {
            ForEach(Array(hints.enumerated()), id: \.offset) { _, hint in
                PPKeyCap(hint.0)
                Text(hint.1)
                    .font(PPFont.caption)
                    .foregroundStyle(PPTheme.secondaryText)
                Text("·")
                    .font(PPFont.caption)
                    .foregroundStyle(PPTheme.tertiaryText)
            }
            Spacer()
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background(Color.primary.opacity(0.03))
    }

    private var hints: [(String, String)] {
        switch viewModel.mode {
        case .ai:
            return [("↑↓", "选择"), ("↩", "复制"), ("Tab", "退出 AI"), ("⌘N", "新建"), ("⌘E", "编辑"), ("Esc", "返回")]
        case .browse:
            return [("↑↓", "选择"), ("↩", "复制"), ("Tab", "AI 推荐"), ("⌘N", "新建"), ("⌘E", "编辑"), ("⌘,", "设置"), ("Esc", "关闭")]
        }
    }
}
