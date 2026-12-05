import AppKit
import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

let clipboardAccent = Color(red: 0.47, green: 0.34, blue: 0.74)

extension Clip {
    var typeLabel: String { image != nil ? "图片" : (isLink ? "链接" : "文本") }
    var typeSymbol: String { image != nil ? "photo" : (isLink ? "link" : "doc.text") }

    var displayTitle: String {
        guard isLink, let separator = title.range(of: "://") else { return title }
        return String(title[separator.upperBound...])
    }
}

private struct OrderedClip: Codable, Transferable {
    let id: UUID

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: UTType(exportedAs: "io.github.ciyuan1234.KiteClipboard.ordered-clip"))
    }
}

@MainActor
final class PickerSession: ObservableObject {
    static let stripHeight: CGFloat = 204
    static let organizerHeight: CGFloat = 153
    @Published var searchFocus = UUID()
    @Published var width: CGFloat = 820
    @Published var query = ""
    var dismiss: () -> Void = {}
}

struct Picker: View {
    @ObservedObject var store: ClipboardStore
    @ObservedObject var session: PickerSession
    @State private var current: Clip.ID?
    @State private var pendingChange: (() -> Void)?
    @State private var confirmRegenerate = false
    @State private var copyFailed = false
    @FocusState private var focus: Focus?

    private enum Focus { case cards, editor }

    private var isOrganizing: Bool { !store.composition.items.isEmpty }
    private var query: String { session.query }

    var body: some View {
        VStack(spacing: 0) {
            if isOrganizing {
                organizer
                Divider()
            }
            searchBar
            cards
            shortcutBar
        }
        .frame(width: session.width)
        .background(.thickMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(.primary.opacity(0.10)).allowsHitTesting(false) }
        .padding(3)
        .tint(clipboardAccent)
        .alert("重新生成输出？", isPresented: $confirmRegenerate) {
            Button("取消", role: .cancel) { pendingChange = nil }
            Button("重新生成") {
                let change = pendingChange
                pendingChange = nil
                store.composition.editedText = nil
                change?()
            }
        } message: {
            Text("重新生成会覆盖你对输出的手动编辑。")
        }
        .alert("无法复制到剪贴板", isPresented: $copyFailed) {
            Button("好", role: .cancel) {}
        }
    }

    private var searchBar: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            SearchField(text: $session.query, focusRequest: session.searchFocus, browse: browse, openFirst: copyCurrent)
                .frame(height: 24)
            if !query.isEmpty {
                Button { session.query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain).accessibilityLabel("清除搜索")
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 4)
        .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 9))
        .padding(.horizontal, 16)
        .padding(.top, 13)
        .padding(.bottom, 4)
    }

    private var shortcutBar: some View {
        HStack(spacing: 12) {
            if store.accessDenied {
                Label("剪贴板访问已关闭", systemImage: "lock")
            } else if store.storageError {
                Label("无法读写本地历史", systemImage: "exclamationmark.triangle")
            } else if !results.isEmpty || isOrganizing {
                shortcutHint("↵", text: isOrganizing ? "复制结果" : "复制")
                if !results.isEmpty {
                    shortcutHint(focus == .cards ? "← →" : "↓", text: "浏览")
                    if focusedClip?.image == nil { shortcutHint("空格", text: "多选") }
                }
            }
            Spacer(minLength: 0)
            shortcutHint("esc", text: "关闭")
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .padding(.horizontal, 17)
        .frame(height: 26)
        .padding(.bottom, 6)
    }

    private func shortcutHint(_ key: String, text: String) -> some View {
        HStack(spacing: 5) {
            Text(key).font(.system(size: 10, weight: .semibold, design: .monospaced))
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 4))
            Text(text)
        }
        .accessibilityElement(children: .combine)
    }

    private var results: [Clip] { store.filteredHistory(query) }

    private var cards: some View {
        let clips = results
        return ScrollViewReader { proxy in
            Group {
                if clips.isEmpty {
                    Text(emptyMessage).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityIdentifier("empty-history")
                } else {
                    ScrollView(.horizontal) {
                        LazyHStack(spacing: 10) {
                            ForEach(clips) { clip in
                                card(clip).id(clip.id)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 7)
                    }
                    .defaultScrollAnchor(.leading)
                    .onChange(of: current) { _, id in
                        if let id { proxy.scrollTo(id) }
                    }
                    .onChange(of: query) { _, _ in
                        current = nil
                        if let first = clips.first { proxy.scrollTo(first.id, anchor: .leading) }
                    }
                }
            }
            .frame(height: 117)
            .focusable(!clips.isEmpty)
            .focused($focus, equals: .cards)
            .focusEffectDisabled()
            .onKeyPress(.leftArrow) { step(-1) }
            .onKeyPress(.rightArrow) { step(1) }
            .onKeyPress(.upArrow) {
                session.searchFocus = UUID()
                return .handled
            }
            .onKeyPress(.space) {
                guard let clip = focusedClip else { return .ignored }
                toggle(clip)
                return .handled
            }
            .onKeyPress(.return) {
                guard isOrganizing || focusedClip != nil else { return .ignored }
                copyCurrent()
                return .handled
            }
        }
    }

    private var focusedClip: Clip? { results.first { $0.id == current } ?? results.first }

    private var emptyMessage: String {
        if !query.isEmpty { return "没有匹配的记录" }
        if store.accessDenied { return "请在系统设置中允许 KiteClipboard 读取剪贴板" }
        if store.isPaused { return "在 KiteClipboard 设置的「隐私」中开启自动记录" }
        if let issue = store.captureIssue { return issue.rawValue }
        return "复制文本、链接或图片，它就会出现在这里"
    }

    private func card(_ clip: Clip) -> some View {
        let number = store.composition.items.firstIndex { $0.id == clip.id }.map { $0 + 1 }
        let highlighted = focus == .cards && focusedClip?.id == clip.id
        return Button {
            if isOrganizing && clip.image == nil { toggle(clip) } else { finishCopy(store.copy(clip)) }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                if let thumbnail = store.previewImage(clip, maxPixels: 360) {
                    Image(nsImage: thumbnail).resizable().scaledToFit()
                        .frame(maxWidth: .infinity)
                        .frame(height: 53)
                        .accessibilityHidden(true)
                } else {
                    Text(verbatim: clip.image != nil || clip.isLink ? clip.displayTitle : String(clip.text.prefix(220)))
                        .lineLimit(2)
                        .font(.system(size: 13, weight: .semibold))
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(.trailing, 23)
                }
                Spacer(minLength: 0)
                HStack(spacing: 5) {
                    Image(systemName: clip.typeSymbol)
                    Text(clip.source ?? clip.typeLabel).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(clip.date, style: .time).monospacedDigit()
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
            .padding(11)
            .frame(width: 186, height: 100)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(isOrganizing && clip.image == nil ? "切换选择 \(clip.title)" : "复制 \(clip.title)")
        .accessibilityValue(number.map { "已选，第 \($0) 项" } ?? "")
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .fill(number != nil ? clipboardAccent.opacity(0.10) : .clear)
                .allowsHitTesting(false)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(highlighted ? clipboardAccent : Color.primary.opacity(0.09),
                              lineWidth: highlighted ? 2 : 1)
                .allowsHitTesting(false)
        }
        .overlay(alignment: .topTrailing) {
            if clip.image == nil {
                Button {
                    toggle(clip)
                } label: {
                    Group {
                        if let number {
                            Text("\(number)").font(.system(size: 11, weight: .semibold, design: .rounded))
                                .foregroundStyle(.white)
                        } else {
                            Image(systemName: "plus").font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 22, height: 22)
                    .background(number != nil ? clipboardAccent : Color.primary.opacity(0.06), in: Circle())
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(number.map { "从第 \($0) 项移除 \(clip.title)" } ?? "选中 \(clip.title)")
                .help(number == nil ? "加入整理" : "移出整理")
                .padding(7)
            }
        }
    }

    private var organizer: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                Label("已选 \(store.composition.items.count) 项", systemImage: "square.stack")
                    .font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 0)
                PickerFormat(format: store.composition.format) { format in
                    if format != store.composition.format {
                        changeComposition { store.composition.format = format }
                    }
                }
                Button("复制结果") { copyCurrent() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(store.composition.text.isEmpty)
            }
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(store.composition.items) { clip in
                        orderedItem(clip)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .frame(height: 27)
            TextEditor(text: Binding(
                get: { store.composition.text },
                set: { store.composition.editedText = $0 == store.composition.generatedText ? nil : $0 }
            ))
            .font(.system(size: 12, design: .monospaced))
            .scrollContentBackground(.hidden)
            .focused($focus, equals: .editor)
            .padding(.horizontal, 5)
            .padding(.vertical, 3)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .accessibilityLabel("输出预览，可编辑")
        }
        .controlSize(.regular)
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .frame(height: PickerSession.organizerHeight)
        .background(clipboardAccent.opacity(0.045))
    }

    private func orderedItem(_ clip: Clip) -> some View {
        let items = store.composition.items
        let index = items.firstIndex { $0.id == clip.id } ?? 0
        return HStack(spacing: 6) {
            HStack(spacing: 5) {
                Text("\(index + 1)").fontWeight(.semibold).foregroundStyle(clipboardAccent)
                Text(verbatim: clip.displayTitle).lineLimit(1)
            }
            .frame(maxWidth: 145)
            .draggable(OrderedClip(id: clip.id))
            .help("拖动可调整顺序")
            .contextMenu {
                Button("向前移动") { move(clip, offset: -1) }.disabled(index == 0)
                Button("向后移动") { move(clip, offset: 1) }.disabled(index == items.count - 1)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("第 \(index + 1) 项，\(clip.title)")
            .accessibilityAction(named: Text("向前移动")) { move(clip, offset: -1) }
            .accessibilityAction(named: Text("向后移动")) { move(clip, offset: 1) }
            Button { toggle(clip) } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.secondary).frame(width: 16, height: 22)
            }
            .buttonStyle(.plain).accessibilityLabel("移除 \(clip.title)").help("移除")
        }
        .font(.system(size: 11))
        .padding(.leading, 9)
        .padding(.trailing, 4)
        .frame(height: 25)
        .background(.primary.opacity(0.065), in: Capsule())
        .dropDestination(for: OrderedClip.self) { dropped, _ in
            guard let id = dropped.first?.id, id != clip.id,
                  items.contains(where: { $0.id == id }) else { return false }
            changeComposition { store.composition.move(id, to: clip.id) }
            return true
        }
    }

    private func move(_ clip: Clip, offset: Int) {
        let items = store.composition.items
        guard let index = items.firstIndex(where: { $0.id == clip.id }),
              items.indices.contains(index + offset) else { return }
        changeComposition { store.composition.move(clip.id, to: items[index + offset].id) }
    }

    private func toggle(_ clip: Clip) {
        guard clip.image == nil else { return }
        changeComposition { store.composition.toggle(clip) }
    }

    private func copyCurrent() {
        if isOrganizing {
            guard !store.composition.text.isEmpty else { return }
            finishCopy(store.copy(store.composition.text), organized: true)
        } else if let clip = focusedClip {
            finishCopy(store.copy(clip))
        }
    }

    private func browse() {
        guard !results.isEmpty else { return }
        current = focusedClip?.id
        focus = .cards
    }

    private func step(_ offset: Int) -> KeyPress.Result {
        let clips = results
        guard let index = clips.firstIndex(where: { $0.id == focusedClip?.id }) else { return .ignored }
        current = clips[min(max(index + offset, 0), clips.count - 1)].id
        return .handled
    }

    private func changeComposition(_ change: @escaping () -> Void) {
        if store.composition.editedText != nil {
            pendingChange = change
            confirmRegenerate = true
        } else {
            change()
        }
    }

    private func finishCopy(_ written: Bool, organized: Bool = false) {
        guard written else {
            copyFailed = true
            return
        }
        if organized {
            store.composition = Composition()
        }
        session.dismiss()
    }
}

private struct PickerFormat: View {
    let format: OutputFormat
    let change: (OutputFormat) -> Void

    var body: some View {
        Menu {
            ForEach(OutputFormat.allCases) { item in
                Button { change(item) } label: {
                    if item == format { Label(item.rawValue, systemImage: "checkmark") }
                    else { Text(item.rawValue) }
                }
            }
        } label: {
            Text(format.rawValue)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel("输出格式")
        .accessibilityValue(format.rawValue)
    }
}
