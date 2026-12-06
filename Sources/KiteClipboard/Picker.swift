import AppKit
import SwiftUI

let clipboardAccent = Color(red: 0.47, green: 0.34, blue: 0.74)

extension Clip {
    var typeLabel: String { image != nil ? "图片" : (isLink ? "链接" : "文本") }
    var typeSymbol: String { image != nil ? "photo" : (isLink ? "link" : "doc.text") }

    var displayTitle: String {
        guard isLink, let separator = title.range(of: "://") else { return title }
        return String(title[separator.upperBound...])
    }
}

@MainActor
final class PickerSession: ObservableObject {
    static let rowHeight: CGFloat = 34
    static let chromeHeight: CGFloat = 76
    @Published var searchFocus = UUID()
    @Published var rowsHeight: CGFloat = 90
    @Published var query = "" { didSet { index = 0 } }
    @Published var index = 0
    @Published var canPaste = false
    @Published var copyFailed = false
    var choose: (Clip) -> Void = { _ in }
}

struct Picker: View {
    @ObservedObject var store: ClipboardStore
    @ObservedObject var session: PickerSession

    private var clips: [Clip] { store.filteredHistory(session.query) }
    private var selectedIndex: Int { min(session.index, max(0, clips.count - 1)) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                SearchField(text: $session.query, focusRequest: session.searchFocus)
            }
            .padding(.horizontal, 12)
            .frame(height: 39)
            Divider()
            results
                .frame(height: session.rowsHeight)
            Divider()
            HStack {
                Text(session.copyFailed ? "无法复制，请再试一次" :
                     (session.canPaste ? "⌘1–9 快选 · ↵ 粘贴" : "⌘1–9 快选 · 复制后按 ⌘V"))
                Spacer()
                Text("esc 关闭")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .frame(height: 29)
        }
        .padding(3)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 12))
    }

    private var results: some View {
        ScrollViewReader { proxy in
            if clips.isEmpty {
                Text(session.query.isEmpty ? "暂无剪贴板历史" : "没有匹配的记录")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(clips.enumerated()), id: \.element.id) { index, clip in
                            row(clip, index: index).id(index)
                        }
                    }
                    .padding(.horizontal, 5)
                }
                .onChange(of: selectedIndex) { _, index in proxy.scrollTo(index) }
                .onChange(of: session.query) { _, _ in proxy.scrollTo(0, anchor: .top) }
            }
        }
    }

    private func row(_ clip: Clip, index: Int) -> some View {
        Button { session.choose(clip) } label: {
            HStack(spacing: 9) {
                Group {
                    if let image = store.previewImage(clip, maxPixels: 80) {
                        Image(nsImage: image).resizable().scaledToFit()
                    } else {
                        Image(systemName: clip.typeSymbol).foregroundStyle(clipboardAccent)
                    }
                }
                .frame(width: 25, height: 23)
                .accessibilityHidden(true)
                Text(verbatim: clip.displayTitle).lineLimit(1)
                Spacer(minLength: 4)
                if index < 9 {
                    Text("⌘\(index + 1)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 7)
            .frame(height: PickerSession.rowHeight)
            .contentShape(Rectangle())
            .background(clipboardAccent.opacity(index == selectedIndex ? 0.13 : 0),
                        in: RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(index == selectedIndex ? .isSelected : [])
    }

}
