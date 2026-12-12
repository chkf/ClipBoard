import SwiftUI
import UIKit

extension EnvironmentValues {
    @Entry var keyboardFeedback: @MainActor () -> Void = {}
}

@MainActor final class KeyboardPresentation: ObservableObject {
    static let hapticsPreference = "KeyboardHapticsEnabled"
    @Published var settings = false
    @Published var ticket: CaptureTicket?
    @Published var receiving = false
    @Published var importMessage: String?
    @Published var categoryRequest: CategoryRequest?
    @Published var heightOffset = 0
    @Published var needsGlobe = false
    @Published var appearanceID = UUID()
}

struct CategoryButton: UIViewRepresentable {
    enum Layout { case strip(height: CGFloat, maximumWidth: CGFloat), card }
    let category: ClipCategory
    let selected: Bool
    let layout: Layout
    let fontSize: CGFloat
    let choose: () -> Void
    let manage: () -> Void

    final class Coordinator: NSObject {
        var owner: CategoryButton
        init(_ owner: CategoryButton) { self.owner = owner }
        @objc func tapped() { owner.choose() }
        @objc func held(_ gesture: UILongPressGestureRecognizer) {
            if gesture.state == .began { owner.manage() }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        let handler = context.coordinator
        button.addTarget(handler, action: #selector(Coordinator.tapped), for: .touchUpInside)
        button.addGestureRecognizer(UILongPressGestureRecognizer(target: handler, action: #selector(Coordinator.held(_:))))
        button.contentEdgeInsets = UIEdgeInsets(top: 0, left: 9, bottom: 0, right: 9)
        button.accessibilityCustomActions = [UIAccessibilityCustomAction(name: "历史操作") { [weak handler] _ in
            guard let handler else { return false }
            handler.owner.manage()
            return true
        }]
        return button
    }
    func updateUIView(_ button: UIButton, context: Context) {
        context.coordinator.owner = self
        let isCard: Bool
        switch layout { case .strip: isCard = false; case .card: isCard = true }
        button.setTitle(isCard ? nil : category.displayName, for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: fontSize, weight: selected ? .medium : .regular)
        button.titleLabel?.lineBreakMode = .byTruncatingTail
        button.setTitleColor(selected ? .label : .label.withAlphaComponent(0.88), for: .normal)
        button.accessibilityLabel = category.displayName
        button.accessibilityHint = "长按打开历史操作"
        button.accessibilityTraits = selected ? [.button, .selected] : .button
        button.accessibilityIdentifier = (isCard ? "folder-" : "tab-") + category.id
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIButton, context: Context) -> CGSize? {
        guard case .strip(let height, let maximumWidth) = layout else {
            return proposal.replacingUnspecifiedDimensions()
        }
        let title = category.displayName as NSString
        let font = UIFont.systemFont(ofSize: fontSize, weight: selected ? .medium : .regular)
        let attributes: [NSAttributedString.Key: Any] = [.font: font]
        let limit = max(1, min(maximumWidth, proposal.width ?? maximumWidth))
        let width = min(limit, max(44, ceil(title.size(withAttributes: attributes).width) + 18))
        return CGSize(width: width, height: height)
    }
}

struct CategoryGrid<Cell: View>: View {
    let categories: [ClipCategory]
    @ViewBuilder var cell: (ClipCategory) -> Cell
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let columns = typeSize.isAccessibilitySize ? 1 : 2
        VStack(spacing: 10) {
            ForEach(Array(stride(from: 0, to: categories.count, by: columns)), id: \.self) { start in
                HStack(spacing: 10) {
                    cell(categories[start]).frame(minWidth: 0, maxWidth: .infinity)
                    if columns == 2 {
                        if start + 1 < categories.count {
                            cell(categories[start + 1]).frame(minWidth: 0, maxWidth: .infinity)
                        } else {
                            Color.clear.frame(maxWidth: .infinity).accessibilityHidden(true)
                        }
                    }
                }.fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct CategoryCard: View {
    let category: ClipCategory
    let selected: Bool
    @Environment(\.colorScheme) private var scheme
    @ScaledMetric(relativeTo: .body) private var fontSize: CGFloat = 19

    var body: some View {
        HStack(spacing: 8) {
            Text(verbatim: category.displayName)
                .font(.system(size: fontSize, weight: selected ? .medium : .regular))
                .foregroundStyle(.primary).multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            if selected {
                Image(systemName: "checkmark").font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(uiColor: .systemBlue)).accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 55, maxHeight: .infinity)
        .background(.white.opacity(scheme == .dark ? (selected ? 0.17 : 0.09) : (selected ? 0.94 : 0.64)),
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// UIKit owns the whole row's hit region, including the blank area after a short label.
struct HistoryRowButton: UIViewRepresentable {
    let row: ClipRow
    let enabled: Bool
    let select: () -> Void

    final class Coordinator {
        var select: () -> Void
        init(_ select: @escaping () -> Void) { self.select = select }
    }
    final class HitButton: UIButton {
        override var isHighlighted: Bool {
            didSet { backgroundColor = UIColor.label.withAlphaComponent(isHighlighted ? 0.08 : 0.015) }
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(select) }
    func makeUIView(context: Context) -> UIButton {
        let button = HitButton(type: .custom)
        button.backgroundColor = UIColor.label.withAlphaComponent(0.015)
        button.accessibilityIdentifier = "historyKey"
        button.addAction(UIAction { [weak coordinator = context.coordinator] _ in coordinator?.select() }, for: .touchUpInside)
        return button
    }
    func updateUIView(_ button: UIButton, context: Context) {
        context.coordinator.select = select
        button.isEnabled = enabled
        button.accessibilityLabel = row.isImage ? "图片" : row.preview
        button.accessibilityValue = row.isPinned ? "已置顶" : nil
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIButton, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height else { return nil }
        return CGSize(width: width, height: height)
    }
}


struct SystemGlobe: UIViewRepresentable {
    let install: (UIButton) -> Void
    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: "globe"), for: .normal)
        button.tintColor = .label
        button.accessibilityLabel = "切换输入法"
        button.accessibilityHint = "轻点切到下一个键盘，长按选择系统键盘或表情符号。"
        button.accessibilityIdentifier = "nextKeyboard"
        install(button)
        return button
    }
    func updateUIView(_ view: UIButton, context: Context) {}
}

struct CategoryDisclosure: UIViewRepresentable {
    let expanded: Bool
    let toggle: () -> Void

    final class Coordinator {
        var toggle: () -> Void
        init(_ toggle: @escaping () -> Void) { self.toggle = toggle }
    }
    func makeCoordinator() -> Coordinator { Coordinator(toggle) }
    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        button.tintColor = .label
        button.accessibilityIdentifier = "expandCategories"
        button.addAction(UIAction { [weak coordinator = context.coordinator] _ in coordinator?.toggle() }, for: .primaryActionTriggered)
        return button
    }
    func updateUIView(_ button: UIButton, context: Context) {
        context.coordinator.toggle = toggle
        button.accessibilityLabel = expanded ? "收起分类" : "展开全部分类"
        let symbol = expanded ? "chevron.up" : "chevron.down"
        button.setImage(UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .medium)), for: .normal)
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UIButton, context: Context) -> CGSize? {
        guard let width = proposal.width, let height = proposal.height else { return nil }
        return CGSize(width: width, height: height)
    }
}
