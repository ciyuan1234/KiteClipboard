import AppKit
import SwiftUI

@MainActor
final class HistoryPresentation: ObservableObject {
    enum Category: String, CaseIterable {
        case all = "全部"
        case text = "文本"
        case links = "链接"
        case images = "图片"

        var symbol: String {
            switch self {
            case .all: "tray"
            case .text: "doc.text"
            case .links: "link"
            case .images: "photo"
            }
        }

        func includes(_ clip: Clip) -> Bool {
            switch self {
            case .all: true
            case .text: !clip.isLink && clip.image == nil
            case .links: clip.isLink
            case .images: clip.image != nil
            }
        }
    }

    @Published private(set) var category = Category.all
    @Published private(set) var query = ""
    @Published var selection: Clip.ID?
    @Published var isOrganizing = false
    @Published var confirmRegenerate = false
    @Published private(set) var copiedID: Clip.ID?
    let store: ClipboardStore
    private var copyFeedback: Task<Void, Never>?
    private var pendingCompositionChange: ((inout Composition) -> Void)?

    init(store: ClipboardStore) {
        self.store = store
        selection = store.history.first?.id
    }

    var clips: [Clip] { store.filteredHistory(query).filter(category.includes) }
    var selected: Clip? { clips.first { $0.id == selection } }
    var isFiltering: Bool {
        category != .all || !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func selectCategory(_ category: Category) {
        self.category = category
        reconcileSelection()
    }

    func search(_ query: String) {
        guard self.query != query else { return }
        self.query = query
        reconcileSelection()
    }

    func reconcileSelection() {
        if selection != nil && selected == nil { selection = clips.first?.id }
    }

    func toggleComposition(_ clip: Clip) {
        changeComposition { $0.toggle(clip) }
    }

    func changeComposition(_ change: @escaping (inout Composition) -> Void) {
        if store.composition.editedText != nil {
            pendingCompositionChange = change
            confirmRegenerate = true
        } else {
            change(&store.composition)
        }
    }

    func finishCompositionChange(confirmed: Bool) {
        let change = pendingCompositionChange
        pendingCompositionChange = nil
        guard confirmed else { return }
        store.composition.editedText = nil
        change?(&store.composition)
    }

    @discardableResult
    func copySelected() -> Bool {
        guard let clip = selected, store.copy(clip) else { return false }
        copyFeedback?.cancel()
        copiedID = clip.id
        copyFeedback = Task { @MainActor in
            do {
                try await Task.sleep(for: .seconds(1.5))
                copiedID = nil
            } catch {}
        }
        return true
    }
}

struct HistorySidebar: View {
    @ObservedObject var model: HistoryPresentation

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(HistoryPresentation.Category.allCases, id: \.self) { category in
                WindowSidebarRow(title: category.rawValue, symbol: category.symbol, isSelected: model.category == category) {
                    model.selectCategory(category)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 9)
        .padding(.top, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("分类")
    }
}

struct WindowSidebarRow: View {
    let title: String
    let symbol: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol)
                    .foregroundStyle(clipboardAccent)
                    .frame(width: 17)
                    .accessibilityHidden(true)
                Text(title).fontWeight(isSelected ? .semibold : .regular)
                Spacer(minLength: 0)
            }
            .font(.system(size: 13))
            .padding(.horizontal, 9)
            .frame(height: 30)
            .contentShape(Rectangle())
            .background(.primary.opacity(isSelected ? 0.09 : 0), in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct HistoryList: View {
    @ObservedObject var model: HistoryPresentation
    @ObservedObject var store: ClipboardStore
    let openSettings: () -> Void

    var body: some View {
        let clips = model.clips
        let groups = Dictionary(grouping: clips) { Calendar.current.startOfDay(for: $0.date) }
        Group {
            if clips.isEmpty {
                emptyList
            } else {
                List(selection: $model.selection) {
                    ForEach(groups.keys.sorted(by: >), id: \.self) { day in
                        Section(dayLabel(day)) {
                            ForEach(groups[day] ?? []) { clip in
                                row(clip)
                                    .tag(clip.id)
                                    .listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12))
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .environment(\.defaultMinListRowHeight, 37)
                .accessibilityLabel("剪贴板历史")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .controlBackgroundColor))
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let message = captureMessage {
                VStack(alignment: .leading, spacing: 0) {
                    Divider()
                    Label(message, systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(10)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(nsColor: .controlBackgroundColor))
            }
        }
    }

    private func row(_ clip: Clip) -> some View {
        let canOrganize = model.isOrganizing && clip.image == nil
        return HStack(spacing: 8) {
            Group {
                if let thumbnail = store.previewImage(clip, maxPixels: 72) {
                    Image(nsImage: thumbnail).resizable().scaledToFit()
                } else {
                    Image(systemName: clip.typeSymbol)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(clipboardAccent)
                }
            }
            .frame(width: 26, height: 25)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: clip.displayTitle)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                HStack {
                    Text(clip.source ?? clip.typeLabel).lineLimit(1)
                    Spacer(minLength: 5)
                    Text(clip.date, style: .time).monospacedDigit()
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 3)
        .padding(.trailing, canOrganize ? 31 : 0)
        .overlay(alignment: .trailing) {
            if canOrganize {
                let checked = store.composition.items.contains { $0.id == clip.id }
                Button { model.toggleComposition(clip) } label: {
                    Image(systemName: checked ? "checkmark.square.fill" : "square")
                        .foregroundStyle(checked ? clipboardAccent : Color.secondary)
                        .frame(width: 29, height: 29)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(checked ? "移出整理" : "加入整理")
            }
        }
    }

    private var captureMessage: String? {
        if store.storageError { return "本地历史无法读写。" }
        if store.isPaused { return nil }
        if store.accessDenied {
            return model.clips.isEmpty ? nil : "在系统设置的「隐私与安全性」中允许 KiteClipboard 访问剪贴板。"
        }
        return model.clips.isEmpty ? store.captureIssue?.rawValue : nil
    }

    private var emptyList: some View {
        ContentUnavailableView {
            if model.isFiltering {
                Label("没有匹配的记录", systemImage: "magnifyingglass")
            } else if !store.isPaused, store.accessDenied {
                Label("剪贴板访问已关闭", systemImage: "lock")
            } else {
                Label("暂无剪贴板历史", systemImage: "tray")
            }
        } description: {
            if !model.isFiltering {
                if store.isPaused {
                    Text("在隐私设置中开启自动记录。")
                } else if store.accessDenied {
                    Text("在系统设置的「隐私与安全性」中允许访问剪贴板。")
                } else {
                    Text("从其他应用复制的文本、链接和图片会显示在这里。")
                }
            }
        } actions: {
            if !model.isFiltering && store.isPaused {
                Button("打开设置", action: openSettings)
            }
        }
    }

    private func dayLabel(_ day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return "今天" }
        if calendar.isDateInYesterday(day) { return "昨天" }
        return day.formatted(date: .abbreviated, time: .omitted)
    }
}

struct HistoryDetail: View {
    @ObservedObject var model: HistoryPresentation
    @ObservedObject var store: ClipboardStore

    var body: some View {
        Group {
            if model.isOrganizing {
                HistoryOrganizer(model: model, store: store)
            } else if let clip = model.selected {
                preview(clip)
            } else {
                Text("未选择项目")
                    .font(.headline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("详情")
        .alert("重新生成输出？", isPresented: $model.confirmRegenerate) {
            Button("取消", role: .cancel) { model.finishCompositionChange(confirmed: false) }
            Button("重新生成") { model.finishCompositionChange(confirmed: true) }
        } message: {
            Text("重新生成会覆盖你对输出的手动编辑。")
        }
    }

    private func preview(_ clip: Clip) -> some View {
        let title = clip.isLink ? (URL(string: clip.text)?.host ?? clip.typeLabel) : clip.displayTitle
        return VStack(alignment: .leading, spacing: 23) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: clip.typeSymbol)
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(clipboardAccent)
                    .frame(width: 24, height: 26)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: title)
                        .font(.title2.weight(.semibold))
                        .lineLimit(2)
                    HStack(spacing: 7) {
                        Text(clip.typeLabel)
                        if let source = clip.source {
                            Text(source).lineLimit(1)
                        }
                        Text(clip.date.formatted(date: .abbreviated, time: .shortened))
                            .lineLimit(1)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            if clip.image != nil {
                if let image = store.previewImage(clip, maxPixels: 2_048) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .accessibilityLabel(clip.title)
                } else {
                    Text("图片无法预览").foregroundStyle(.secondary)
                }
            } else {
                ViewThatFits(in: .vertical) {
                    previewText(clip).fixedSize(horizontal: false, vertical: true)
                    ScrollView { previewText(clip) }
                }
                Spacer(minLength: 0)
            }
        }
        .id(clip.id)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func previewText(_ clip: Clip) -> some View {
        Text(verbatim: clip.text)
            .font(.body)
            .lineSpacing(4)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .textSelection(.enabled)
    }
}
