import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

private struct OrderedClip: Codable, Transferable {
    let id: UUID

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: UTType(exportedAs: "io.github.ciyuan1234.KiteClipboard.ordered-clip"))
    }
}

struct HistoryOrganizer: View {
    @ObservedObject var model: HistoryPresentation
    @ObservedObject var store: ClipboardStore
    @State private var copyFailed = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("整理输出").font(.headline)
                Spacer()
                PickerFormat(format: store.composition.format) { format in
                    if format != store.composition.format {
                        model.changeComposition { $0.format = format }
                    }
                }
                Button(copied ? "已复制" : "复制结果") {
                    copyFailed = !store.copy(store.composition.text)
                    copied = !copyFailed
                    if copied { store.composition = Composition() }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(store.composition.text.isEmpty)
            }
            if store.composition.items.isEmpty {
                ContentUnavailableView("从历史中勾选内容", systemImage: "square.stack",
                                       description: Text("文本和链接会按勾选顺序加入整理。"))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Text("已选 \(store.composition.items.count) 项").font(.caption).foregroundStyle(.secondary)
                ScrollView(.horizontal) {
                    HStack(spacing: 6) {
                        ForEach(store.composition.items) { clip in orderedItem(clip) }
                    }
                }
                .frame(height: 29)
                TextEditor(text: Binding(
                    get: { store.composition.text },
                    set: { store.composition.editedText = $0 == store.composition.generatedText ? nil : $0 }
                ))
                .font(.system(.body, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(7)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityLabel("输出预览，可编辑")
            }
        }
        .padding(18)
        .tint(clipboardAccent)
        .onChange(of: store.composition.items.isEmpty) { _, empty in if !empty { copied = false } }
        .alert("无法复制到剪贴板", isPresented: $copyFailed) {
            Button("好", role: .cancel) {}
        }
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
            Button { model.toggleComposition(clip) } label: {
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
            model.changeComposition { $0.move(id, to: clip.id) }
            return true
        }
    }

    private func move(_ clip: Clip, offset: Int) {
        let items = store.composition.items
        guard let index = items.firstIndex(where: { $0.id == clip.id }),
              items.indices.contains(index + offset) else { return }
        model.changeComposition { $0.move(clip.id, to: items[index + offset].id) }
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
