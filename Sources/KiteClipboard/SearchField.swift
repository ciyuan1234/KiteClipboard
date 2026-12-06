import AppKit
import SwiftUI

struct SearchField: NSViewRepresentable {
    @Binding var text: String
    let focusRequest: UUID

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.placeholderString = "搜索剪贴板历史"
        field.setAccessibilityLabel("搜索剪贴板历史")
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 14)
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        if let editor = field.currentEditor() as? NSTextView {
            if !editor.hasMarkedText(), editor.string != text { editor.string = text }
        } else if field.stringValue != text {
            field.stringValue = text
        }
        guard coordinator.lastFocus != focusRequest else { return }
        coordinator.lastFocus = focusRequest
        DispatchQueue.main.async { [weak field] in
            guard let field, field.window?.isKeyWindow == true else { return }
            field.window?.makeFirstResponder(field)
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: SearchField
        var lastFocus: UUID?

        init(_ parent: SearchField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

    }
}
