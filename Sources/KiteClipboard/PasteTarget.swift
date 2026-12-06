import AppKit
import ApplicationServices
import Carbon

@MainActor
struct PasteTarget {
    let pid: pid_t
    let window: AXUIElement?
    let element: AXUIElement?
    let range: CFRange?
    let editable: Bool
    let anchor: CGRect?

    var canPaste: Bool {
        editable && window != nil && element != nil && pid != ProcessInfo.processInfo.processIdentifier
            && AXIsProcessTrusted() && CGPreflightPostEventAccess() && !IsSecureEventInputEnabled()
    }

    static func capture(for app: NSRunningApplication) -> Self {
        capture(for: app, locateCaret: true)
    }

    private static func capture(for app: NSRunningApplication, locateCaret: Bool) -> Self {
        let pid = app.processIdentifier
        let application = AXUIElementCreateApplication(pid)
        let trusted = AXIsProcessTrusted()
        if trusted { AXUIElementSetMessagingTimeout(application, 0.08) }
        let element = trusted ? uiElement(application, kAXFocusedUIElementAttribute) : nil
        let window = trusted ? uiElement(application, kAXFocusedWindowAttribute) : nil
        let role = element.flatMap { attribute($0, kAXRoleAttribute) as? String }
        let subrole = element.flatMap { attribute($0, kAXSubroleAttribute) as? String }
        let enabled = element.flatMap { attribute($0, kAXEnabledAttribute) as? Bool } ?? true
        let editable = enabled && [kAXTextFieldRole, kAXTextAreaRole, kAXComboBoxRole].contains(role ?? "")
            && subrole != kAXSecureTextFieldSubrole
        let selection = editable ? element.flatMap(selectedRange) : nil
        let anchor = editable && locateCaret ? element.flatMap { caret(in: $0, range: selection) ?? fieldEdge(of: $0) } : nil
        return Self(pid: pid, window: window, element: element, range: selection,
                    editable: editable, anchor: anchor.flatMap(appKitRect))
    }

    func pasteIfCurrent(clipboardChange: Int, currentChange: () -> Int) -> Bool {
        guard canPaste, let window, let element, let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier == pid else { return false }
        let current = Self.capture(for: app, locateCaret: false)
        guard current.canPaste, let currentWindow = current.window, let currentElement = current.element,
              CFEqual(window, currentWindow), CFEqual(element, currentElement),
              range.map({ current.range?.location == $0.location && current.range?.length == $0.length }) ?? true,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              currentChange() == clipboardChange,
              let down = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false) else { return false }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.postToPid(pid)
        up.postToPid(pid)
        return true
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result
    }

    private static func uiElement(_ application: AXUIElement, _ name: String) -> AXUIElement? {
        guard let result = attribute(application, name), CFGetTypeID(result) == AXUIElementGetTypeID() else { return nil }
        return (result as! AXUIElement)
    }

    private static func value<T>(_ result: CFTypeRef?, as type: AXValueType, into output: inout T) -> Bool {
        guard let result, CFGetTypeID(result) == AXValueGetTypeID() else { return false }
        let ax = result as! AXValue
        guard AXValueGetType(ax) == type else { return false }
        return withUnsafeMutablePointer(to: &output) { AXValueGetValue(ax, type, $0) }
    }

    private static func selectedRange(in element: AXUIElement) -> CFRange? {
        var range = CFRange()
        return value(attribute(element, kAXSelectedTextRangeAttribute), as: .cfRange, into: &range)
            && range.location >= 0 && range.length >= 0 ? range : nil
    }

    private static func caret(in element: AXUIElement, range: CFRange?) -> CGRect? {
        guard var range, let argument = AXValueCreate(.cfRange, &range) else { return nil }
        var result: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, kAXBoundsForRangeParameterizedAttribute as CFString,
                                                          argument, &result) == .success else { return nil }
        var rect = CGRect.zero
        return value(result, as: .cgRect, into: &rect) && rect.height > 0 ? rect : nil
    }

    private static func fieldEdge(of element: AXUIElement) -> CGRect? {
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard value(attribute(element, kAXPositionAttribute), as: .cgPoint, into: &origin),
              value(attribute(element, kAXSizeAttribute), as: .cgSize, into: &size),
              size.width > 0, size.height > 0 else { return nil }
        // Prefer a small anchor near the field's top edge for large editors.
        return CGRect(origin: origin, size: CGSize(width: 0, height: min(size.height, 28)))
    }

    private static func appKitRect(_ rect: CGRect) -> CGRect? {
        guard let top = NSScreen.screens.first?.frame.maxY,
              [rect.minX, rect.minY, rect.width, rect.height].allSatisfy(\.isFinite) else { return nil }
        let converted = CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
        return NSScreen.screens.contains { $0.frame.contains(CGPoint(x: converted.midX, y: converted.midY)) }
            ? converted : nil
    }
}

enum PickerPlacement {
    static func fallbackFrame(pointer: CGPoint, visible: CGRect, size: CGSize) -> CGRect {
        let workingArea = visible.insetBy(dx: 12, dy: 36)
        if workingArea.contains(pointer) {
            return frame(anchor: CGRect(origin: pointer, size: .zero), visible: visible, size: size)
        }
        let width = min(size.width, max(0, visible.width - 16))
        let height = min(size.height, max(0, visible.height - 16))
        return CGRect(x: visible.midX - width / 2, y: visible.midY - height / 2, width: width, height: height)
    }

    static func frame(anchor: CGRect, visible: CGRect, size: CGSize) -> CGRect {
        let margin: CGFloat = 8
        let area = visible.insetBy(dx: margin, dy: margin)
        let width = min(size.width, max(0, area.width))
        let height = min(size.height, max(0, area.height))
        let below = anchor.minY - 6 - height
        let above = anchor.maxY + 6
        let y = below >= area.minY || area.maxY - above < anchor.minY - area.minY ? below : above
        return CGRect(x: min(max(anchor.minX, area.minX), area.maxX - width),
                      y: min(max(y, area.minY), area.maxY - height), width: width, height: height)
    }
}
