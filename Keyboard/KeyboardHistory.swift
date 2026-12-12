import SwiftUI
import UIKit

// Retain one native label across controller activation and SwiftUI updates.
// A nil value represents a page we have not read yet, not a confirmed empty one.
private struct HistoryNotice: UIViewRepresentable {
    let value: String?
    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.text = value
        label.accessibilityIdentifier = "historyNotice"
        label.textAlignment = .center
        label.numberOfLines = 0
        label.textColor = .secondaryLabel
        label.font = .preferredFont(forTextStyle: .subheadline)
        label.adjustsFontForContentSizeCategory = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }
    func updateUIView(_ label: UILabel, context: Context) {
        guard label.text != value else { return }
        UIView.performWithoutAnimation {
            label.text = value
            label.setNeedsDisplay()
            label.layer.displayIfNeeded()
        }
    }
}

struct KeyboardHistory: View {
    @ObservedObject var session: ClipboardSession
    @ObservedObject var presentation: KeyboardPresentation
    let select: (ClipRow) -> Void
    let receive: () -> Void
    let applyCategory: (CategoryRequest) -> Void
    let adjustHeight: (Int?) -> Void
    let globe: (UIButton) -> Void

    private enum Panel: Equatable { case history, categories, file(ClipRow), actions, clear }
    @State private var panel: Panel = .history
    @AppStorage("ClipboardRecentFiling") private var recentFiling = Data()
    @AppStorage(KeyboardPresentation.hapticsPreference) private var hapticsEnabled = true
    @Environment(\.keyboardFeedback) private var feedback
    @Environment(\.displayScale) private var displayScale
    @ScaledMetric(relativeTo: .title3) private var categorySize: CGFloat = 20

    var body: some View {
        GeometryReader { bounds in
            let headerHeight = min(bounds.size.height, max(47, ceil(categorySize * 1.2) + 16))
            let available = max(1, bounds.size.height - headerHeight)
            let rowCount = max(1, min(floor(available / 44), (available / 49).rounded()))
            let rowHeight = available / rowCount
            VStack(spacing: 0) {
                if presentation.ticket != nil {
                    VStack(spacing: 10) {
                        Text("接收 Clipboard 主 App 的待存记录").font(.headline)
                        if !session.fullAccess { note("请在键盘设置中允许完全访问。") }
                        if let message = presentation.importMessage ?? session.message { note(message) }
                        Button(presentation.receiving ? "接收中…" : "存入键盘") { feedback(); receive() }
                            .buttonStyle(.borderedProminent)
                            .disabled(!session.loaded || !session.fullAccess || presentation.receiving)
                            .accessibilityIdentifier("receiveBatch")
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    if presentation.needsGlobe {
                        SystemGlobe(install: globe).frame(width: 44, height: headerHeight)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else if let request = presentation.categoryRequest {
                    VStack(spacing: 8) {
                        let existing = session.categories.first { $0.id == request.category.id }
                        if request.operation == .rename, let existing {
                            Text("将「" + existing.displayName + "」改为「" + request.category.displayName + "」").font(.headline).lineLimit(3)
                        } else if request.operation == .remove, let existing {
                            Text("删除「" + existing.displayName + "」").font(.headline).lineLimit(2)
                        } else { Text(request.title).font(.headline).lineLimit(2) }
                        if request.operation == .remove { note("移出分类后，未置顶的记录按历史保留期限清理。") }
                        if let message = session.message { note(message) }
                        if !session.fullAccess { note("请在键盘设置中允许完全访问，然后重试。") }
                        Button("应用分类更改") { feedback(); applyCategory(request) }
                            .buttonStyle(.borderedProminent).disabled(!session.loaded || !session.fullAccess)
                            .accessibilityIdentifier("applyCategoryChange")
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                    if presentation.needsGlobe {
                        SystemGlobe(install: globe).frame(width: 44, height: headerHeight)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else if presentation.settings {
                    settings
                    if presentation.needsGlobe {
                        SystemGlobe(install: globe).frame(width: 44, height: headerHeight)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else if case .file(let row) = panel {
                    ZStack {
                        VStack(spacing: 0) {
                            Text("归类到").font(.headline)
                            Text(verbatim: row.isImage ? "图片" : row.preview).font(.caption).lineLimit(1).foregroundStyle(.secondary)
                        }.padding(.horizontal, 65)
                        HStack {
                            Button("取消") { panel = .history }
                            Spacer()
                            if presentation.needsGlobe { SystemGlobe(install: globe).frame(width: 44) }
                        }.padding(.horizontal, 12)
                    }.frame(height: headerHeight)
                    categoryList(row).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    categoryStrip(height: headerHeight, width: bounds.size.width)
                        .frame(height: headerHeight)
                    if panel == .categories {
                        expandedCategories
                    } else {
                        content(rowHeight: rowHeight).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .onChange(of: presentation.appearanceID) { _, _ in panel = .history }
        .onChange(of: session.fullAccess) { _, access in if !access { panel = .history } }
        .onChange(of: session.message ?? session.captureError) { _, message in
            if let message { UIAccessibility.post(notification: .announcement, argument: message) }
        }
    }

    private func categoryStrip(height: CGFloat, width: CGFloat) -> some View {
        let expanded = panel == .categories
        let usableWidth = max(1, width - 48 - (presentation.needsGlobe ? 44 : 0))
        return HStack(alignment: .top, spacing: 0) {
            if presentation.needsGlobe { SystemGlobe(install: globe).frame(width: 44, height: height) }
            if expanded {
                Text("全部分类").font(.headline).padding(.leading, 16)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            } else {
                ScrollViewReader { scroll in
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 1) {
                            ForEach(session.categories) { group in
                                CategoryButton(category: group, selected: session.category == group.id,
                                               layout: .strip(height: height, maximumWidth: usableWidth), fontSize: categorySize,
                                               choose: { feedback(); browse(group) }, manage: { feedback(); panel = .actions })
                                    .id(group.id)
                            }
                        }
                    }.padding(.horizontal, 2).scrollIndicators(.hidden).clipped()
                        .onChange(of: session.category, initial: true) { _, value in scroll.scrollTo(value, anchor: .center) }
                }
            }
            CategoryDisclosure(expanded: expanded) {
                feedback()
                panel = expanded ? .history : .categories
            }
            .frame(width: 44, height: height)
            .overlay(alignment: .leading) {
                Rectangle().fill(Color(uiColor: .separator).opacity(0.55))
                    .frame(width: 1 / displayScale, height: min(27, height)).allowsHitTesting(false)
            }
        }
    }

    private var expandedCategories: some View {
        ScrollViewReader { scroll in
            ScrollView {
                CategoryGrid(categories: session.categories) { group in
                    let selected = session.category == group.id
                    CategoryCard(category: group, selected: selected)
                        .accessibilityHidden(true)
                        .overlay {
                            CategoryButton(category: group, selected: selected, layout: .card, fontSize: categorySize,
                                           choose: { feedback(); browse(group) },
                                           manage: { feedback(); panel = .actions })
                        }.id(group.id)
                }.padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 12)
            }.onAppear {
                if session.category != ClipCategory.all.id { scroll.scrollTo(session.category, anchor: .center) }
            }
        }
    }

    private func browse(_ category: ClipCategory) {
        session.selectCategory(category.id)
        panel = .history
    }

    @ViewBuilder private func content(rowHeight: CGFloat) -> some View {
        switch panel {
        case .history:
            // Don't construct a scrolling list for a confirmed empty page.
            // Keep its notice centered in the same viewport through reconnection.
            if session.rows.isEmpty {
                HistoryNotice(value: session.emptyHistoryNotice).padding(.horizontal, 12)
            } else {
                history(rowHeight: rowHeight)
            }
        case .actions:
            VStack(spacing: 4) {
                HStack(spacing: 20) {
                    Button("撤销上一步") { feedback(); session.undo(); panel = .history }
                        .disabled(!session.fullAccess || !session.undoAvailable).accessibilityIdentifier("undoHistory")
                    Button("清理未归档记录") { feedback(); requestClear() }
                        .disabled(!session.fullAccess || session.ordinaryCount == 0).accessibilityIdentifier("clearHistory")
                }
                Button("取消") { panel = .history }.accessibilityIdentifier("cancelActions")
            }.buttonStyle(.borderless).controlSize(.large)
        case .categories, .file: EmptyView()
        case .clear:
            VStack(spacing: 6) {
                Text("清空 \(session.ordinaryCount) 条未归档、未置顶的记录？")
                    .font(.subheadline.weight(.medium)).multilineTextAlignment(.center)
                HStack(spacing: 18) {
                    Button("取消") { panel = .history }.foregroundStyle(.primary).accessibilityIdentifier("cancelClear")
                    Button("清空") { feedback(); clearOrdinary() }
                        .foregroundStyle(Color(uiColor: .systemBlue)).accessibilityIdentifier("confirmClear")
                }.buttonStyle(.plain).font(.body.weight(.medium)).controlSize(.large)
            }
        }
    }

    private func categoryList(_ row: ClipRow) -> some View {
        let recentIDs = (try? JSONDecoder().decode([String].self, from: recentFiling)) ?? []
        let folders = session.categories.filter { $0.id != ClipCategory.all.id }
        let recent = recentIDs.compactMap { id in folders.first { $0.id == id && id != row.categoryID } }
        let others = folders.filter { group in !recent.contains(group) }
        return ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                if !recent.isEmpty {
                    Text("最近使用").font(.caption).foregroundStyle(.secondary)
                    folderGrid(recent, filing: row)
                }
                folderGrid(others, filing: row)
                if row.categoryID != nil {
                    Button("移出分类") {
                        feedback()
                        session.perform(.move(row.id, to: ClipCategory.unfiledID))
                        panel = .history
                    }.controlSize(.large).accessibilityIdentifier("unfileRecord")
                } else if folders.isEmpty {
                    note("可在主 App 的「分类管理」中新建分类。")
                }
            }.padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 12)
        }
    }

    private func folderGrid(_ categories: [ClipCategory], filing row: ClipRow) -> some View {
        CategoryGrid(categories: categories) { category in
            Button {
                feedback()
                session.perform(.move(row.id, to: category.id))
                var recent = (try? JSONDecoder().decode([String].self, from: recentFiling)) ?? []
                recent.removeAll { $0 == category.id }; recent.insert(category.id, at: 0)
                if let data = try? JSONEncoder().encode(Array(recent.prefix(3))) { recentFiling = data }
                panel = .history
            } label: {
                CategoryCard(category: category, selected: category.id == row.categoryID)
            }.buttonStyle(.plain).disabled(category.id == row.categoryID)
                .accessibilityIdentifier("folder-" + category.id)
        }
    }

    private func requestClear() {
        if session.fullAccess && session.ordinaryCount > 0 { panel = .clear }
    }

    private func clearOrdinary() {
        guard session.fullAccess, session.ordinaryCount > 0 else { return }
        session.perform(.clearOrdinary)
        panel = .history
    }

    private func history(rowHeight: CGFloat) -> some View {
        List {
            ForEach(session.rows) { row in
                ZStack(alignment: .leading) {
                    HistoryRowButton(row: row, enabled: session.fullAccess || !row.isImage) { feedback(); select(row) }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    HStack(spacing: 7) {
                        if row.isPinned { Image(systemName: "pin.fill").font(.caption).foregroundStyle(.secondary) }
                        ClipLabel(row: row, session: session, keyHeight: rowHeight)
                    }
                    .padding(.horizontal, 15)
                    .allowsHitTesting(false).accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity).frame(height: rowHeight)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(Color(uiColor: .separator).opacity(0.5))
                        .frame(height: 1 / displayScale).padding(.horizontal, 15).allowsHitTesting(false)
                }
                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                    if session.fullAccess {
                        Button { feedback(); session.perform(.pin(row.id,!row.isPinned)) }
                            label: { Label(row.isPinned ? "取消置顶" : "置顶", systemImage: row.isPinned ? "pin.slash" : "pin.fill") }
                            .tint(.orange)
                    }
                }
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    if session.fullAccess {
                        Button(role: .destructive) { feedback(); session.perform(.remove(row.id)) }
                            label: { Label("删除", systemImage: "trash") }
                        Button { feedback(); panel = .file(row) } label: { Label("归类", systemImage: "folder") }.tint(.blue)
                    }
                }
                .listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(Color.clear)
                .task { await session.nextPage(after: row) }
            }
        }.listStyle(.plain).listRowSpacing(0).scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 0).environment(\.layoutDirection, .leftToRight)
            .contentMargins(.vertical, 0, for: .scrollContent)
    }

    private func note(_ text: String) -> some View { Text(text).font(.subheadline).foregroundStyle(.secondary) }

    private var settings: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if !session.fullAccess { note("打开键盘的「允许完全访问」后即可修改历史设置。") }
                if let message = session.message { note(message) }
                Text("历史保留期限").font(.subheadline.weight(.semibold))
                Picker("保留期限", selection: Binding(get: { session.settings.retention }, set: { days in
                    Task { await session.edit { try await $0.retention(days) } }
                })) { ForEach(HistorySettings.durations, id: \.self) { days in Text("\(days) 天").tag(days) } }
                    .pickerStyle(.segmented).accessibilityIdentifier("retentionDays").disabled(!session.fullAccess || !session.loaded)
                Text("未归档记录从最近一次复制起计时。置顶和已归类的记录长期保留。")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("插入后自动切换键盘", isOn: Binding(get: { session.settings.autoSwitch }, set: { enabled in
                    Task { await session.edit { try await $0.autoSwitch(enabled) } }
                })).font(.subheadline).accessibilityIdentifier("autoSwitch").disabled(!session.fullAccess || !session.loaded)
                Toggle("按键触感", isOn: $hapticsEnabled)
                    .font(.subheadline).accessibilityIdentifier("keyboardHaptics")
                HStack {
                    Text("键盘高度").font(.subheadline.weight(.semibold))
                    Spacer()
                    Button("默认") { adjustHeight(nil) }.font(.caption)
                    Stepper(presentation.heightOffset.formatted(.number.sign(strategy: .always())) + " pt",
                            onIncrement: { adjustHeight(2) }, onDecrement: { adjustHeight(-2) })
                        .fixedSize().font(.subheadline).accessibilityIdentifier("heightAdjustment")
                }
            }.padding(10)
        }
    }
}
