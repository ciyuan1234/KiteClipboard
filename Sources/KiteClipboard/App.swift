import AppKit
import Carbon
import Combine
import SwiftUI

@main
struct KiteClipboard {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppController()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}

private final class PickerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class AppController: NSObject, NSApplicationDelegate {
    private let store = ClipboardStore()
    private let session = PickerSession()
    private let shortcut = Shortcut()
    private var status: NSStatusItem?
    private var panel: NSPanel?
    private var mainWindow: HistoryWindowController?
    private var eventMonitor: Any?
    private var pickerLocalClickMonitor: Any?
    private var pickerGlobalClickMonitor: Any?
    private var subscriptions = Set<AnyCancellable>()
    private var pasteTarget: PasteTarget?
    private var pickerAnchor: CGRect?
    private var pickerPointer: CGPoint?
    private var preparingPicker = false
    private var finishedLaunching = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppAppearance.saved.apply()
        configureDockIcon()
        configureMenu()
        configureMainMenu()
        session.choose = { [weak self] clip in self?.choose(clip) }
        shortcut.install { [weak self] in self?.togglePicker() }
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let panel = self.panel, panel.isKeyWindow,
                  event.window == nil || event.window === panel else { return event }
            if let input = panel.firstResponder as? NSTextInputClient, input.hasMarkedText() { return event }
            let modifiers = event.modifierFlags.intersection([.command, .shift, .control, .option])
            if event.keyCode == UInt16(kVK_Escape), modifiers.isEmpty {
                self.hidePicker()
                return nil
            }
            if modifiers.isEmpty {
                let results = self.store.filteredHistory(self.session.query)
                guard !results.isEmpty else { return event }
                let index = min(self.session.index, results.count - 1)
                switch Int(event.keyCode) {
                case kVK_UpArrow: self.session.index = max(0, index - 1); return nil
                case kVK_DownArrow: self.session.index = min(results.count - 1, index + 1); return nil
                case kVK_Return, kVK_ANSI_KeypadEnter:
                    if !event.isARepeat { self.choose(results[index]) }
                    return nil
                default: break
                }
            }
            if modifiers == .command, let key = event.charactersIgnoringModifiers,
               key.count == 1, let number = Int(key), (1...9).contains(number) {
                let results = self.store.filteredHistory(self.session.query)
                if !event.isARepeat, results.indices.contains(number - 1) { self.choose(results[number - 1]) }
                return nil
            }
            return event
        }
        session.$query.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.layoutVisiblePicker()
        }.store(in: &subscriptions)
        store.$history.receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.layoutVisiblePicker()
        }.store(in: &subscriptions)
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(frontAppChanged),
                                                          name: NSWorkspace.didActivateApplicationNotification, object: nil)
        store.start()
        finishedLaunching = true
        showInitialWindowIfActive()
    }

    private func configureDockIcon() {
        guard #available(macOS 26, *),
              let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
              let icon = NSImage(contentsOf: url) else { return }
        let tile = NSApp.dockTile
        let view = NSImageView(frame: NSRect(origin: .zero, size: tile.size))
        view.image = icon
        view.imageScaling = .scaleProportionallyUpOrDown
        // Draw the artwork directly so the system does not wrap it in a second plate.
        tile.contentView = view
        tile.display()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        showInitialWindowIfActive()
    }

    private func showInitialWindowIfActive() {
        guard finishedLaunching, NSApp.isActive, mainWindow == nil, !preparingPicker,
              panel?.isVisible != true else { return }
        showMainWindow(activate: false)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !preparingPicker, panel?.isVisible != true else { return false }
        store.capturePendingCopy(from: NSWorkspace.shared.frontmostApplication)
        showMainWindow(activate: false)
        return false
    }

    private func configureMenu() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "clipboard", accessibilityDescription: "KiteClipboard")
        item.button?.image?.isTemplate = true
        item.button?.toolTip = "KiteClipboard"
        let menu = NSMenu()
        menu.addItem(menuItem("打开历史窗口", action: #selector(showHistory), key: ""))
        menu.addItem(menuItem("打开剪贴板", action: #selector(showPicker), key: ""))
        menu.addItem(.separator())
        menu.addItem(menuItem("设置…", action: #selector(showSettings), key: ","))
        menu.addItem(menuItem("退出 KiteClipboard", action: #selector(quit), key: "q"))
        item.menu = menu
        status = item
    }

    private func configureMainMenu() {
        let menu = NSMenu()
        let app = NSMenuItem()
        app.submenu = NSMenu(title: "KiteClipboard")
        app.submenu?.addItem(menuItem("关于 KiteClipboard", action: #selector(showAbout), key: ""))
        app.submenu?.addItem(.separator())
        app.submenu?.addItem(menuItem("设置…", action: #selector(showSettings), key: ","))
        app.submenu?.addItem(.separator())
        app.submenu?.addItem(menuItem("退出 KiteClipboard", action: #selector(quit), key: "q"))
        menu.addItem(app)

        let edit = NSMenuItem()
        let commands = NSMenu(title: "编辑")
        commands.addItem(withTitle: "撤销", action: NSSelectorFromString("undo:"), keyEquivalent: "z")
        let redo = commands.addItem(withTitle: "重做", action: NSSelectorFromString("redo:"), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        commands.addItem(.separator())
        commands.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        commands.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        commands.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        commands.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.submenu = commands
        menu.addItem(edit)

        let window = NSMenuItem()
        let windows = NSMenu(title: "窗口")
        windows.addItem(menuItem("剪贴板历史", action: #selector(showHistory), key: "0"))
        windows.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        window.submenu = windows
        menu.addItem(window)
        NSApp.windowsMenu = windows
        NSApp.mainMenu = menu
    }

    private func menuItem(_ title: String, action: Selector, key: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    @objc private func showAbout() { NSApp.orderFrontStandardAboutPanel(nil) }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func screenChanged() {
        layoutVisiblePicker()
    }

    @objc private func frontAppChanged(_ notification: Notification) {
        guard let pasteTarget,
              let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
              app.processIdentifier != pasteTarget.pid,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier else { return }
        hidePicker()
    }

    private func togglePicker() {
        if panel?.isVisible == true { hidePicker() }
        else { showPicker() }
    }

    @objc private func showPicker() {
        guard !preparingPicker, panel?.isVisible != true else { return }
        preparingPicker = true
        defer { preparingPicker = false }
        let app = NSWorkspace.shared.frontmostApplication
        let target = app.map(PasteTarget.capture(for:))
        store.capturePendingCopy(from: app)
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == app?.processIdentifier else { return }
        pasteTarget = target
        pickerAnchor = target?.anchor
        pickerPointer = NSEvent.mouseLocation
        session.query = ""
        session.index = 0
        session.canPaste = target?.canPaste == true
        session.copyFailed = false
        let picker = panel ?? makePanel()
        layout(picker)
        picker.orderFrontRegardless()
        picker.makeKey()
        monitorClicksOutsidePicker()
    }

    private func makePanel() -> NSPanel {
        let panel = PickerPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.moveToActiveSpace, .canJoinAllApplications, .ignoresCycle]
        panel.setAccessibilityLabel("KiteClipboard 剪贴板")
        let hosting = NSHostingView(rootView: Picker(store: store, session: session))
        hosting.sizingOptions = []
        panel.contentView = hosting
        NotificationCenter.default.addObserver(self, selector: #selector(focusPickerSearch),
                                               name: NSWindow.didBecomeKeyNotification, object: panel)
        self.panel = panel
        return panel
    }

    @objc private func focusPickerSearch() {
        session.searchFocus = UUID()
    }

    private func monitorClicksOutsidePicker() {
        let buttons: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        pickerLocalClickMonitor = NSEvent.addLocalMonitorForEvents(matching: buttons) { [weak self] event in
            if let self, let panel = self.panel, event.window !== panel,
               !panel.frame.contains(NSEvent.mouseLocation) { self.hidePicker() }
            return event
        }
        pickerGlobalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: buttons) { [weak self] _ in
            self?.hidePicker()
        }
    }

    private func layout(_ panel: NSPanel) {
        guard let pointer = pickerPointer else { return }
        let anchorScreen = pickerAnchor.flatMap { anchor in
            NSScreen.screens.first { $0.frame.contains(CGPoint(x: anchor.midX, y: anchor.midY)) }
        }
        let pointerScreen = NSScreen.screens.first { $0.frame.contains(pointer) }
        guard let visible = (anchorScreen ?? pointerScreen ?? NSScreen.main)?.visibleFrame else { return }
        let count = min(9, store.filteredHistory(session.query).count)
        let height = PickerSession.chromeHeight + max(66, CGFloat(count) * PickerSession.rowHeight)
        let size = CGSize(width: 364, height: height)
        let frame: CGRect
        if let anchor = pickerAnchor, anchorScreen != nil {
            frame = PickerPlacement.frame(anchor: anchor, visible: visible, size: size)
        } else {
            frame = PickerPlacement.fallbackFrame(pointer: pointer, visible: visible, size: size)
        }
        let rowsHeight = max(0, frame.height - PickerSession.chromeHeight)
        if session.rowsHeight != rowsHeight { session.rowsHeight = rowsHeight }
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }

    private func layoutVisiblePicker() {
        if let panel, panel.isVisible { layout(panel) }
    }

    private func choose(_ clip: Clip) {
        guard panel?.isVisible == true else { return }
        guard store.copy(clip) else { session.copyFailed = true; return }
        let change = store.lastWrittenChangeCount
        let target = pasteTarget
        hidePicker()
        guard let target, target.canPaste else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.panel?.isVisible != true else { return }
            _ = target.pasteIfCurrent(clipboardChange: change) { self.store.pasteboardChangeCount }
        }
    }

    private func hidePicker() {
        if let pickerLocalClickMonitor { NSEvent.removeMonitor(pickerLocalClickMonitor) }
        if let pickerGlobalClickMonitor { NSEvent.removeMonitor(pickerGlobalClickMonitor) }
        pickerLocalClickMonitor = nil
        pickerGlobalClickMonitor = nil
        pasteTarget = nil
        pickerAnchor = nil
        pickerPointer = nil
        guard let panel, panel.isVisible else { return }
        panel.orderOut(nil)
    }

    @objc private func showHistory() {
        store.capturePendingCopy(from: NSWorkspace.shared.frontmostApplication)
        showMainWindow { $0.showHistoryPage() }
    }

    @objc private func showSettings() {
        showMainWindow { $0.showPreferences() }
    }

    private func showMainWindow(activate: Bool = true, _ navigate: (HistoryWindowController) -> Void = { _ in }) {
        hidePicker()
        if mainWindow == nil {
            mainWindow = HistoryWindowController(
                store: store,
                shortcut: shortcut,
                openQuickPicker: { [weak self] in self?.togglePicker() }
            )
        }
        guard let mainWindow else { return }
        navigate(mainWindow)
        if activate && !NSApp.isActive { NSApp.activate() }
        mainWindow.showWindow(nil)
    }
}

@MainActor
final class Shortcut: ObservableObject {
    @Published private(set) var title: String
    @Published private(set) var error: String?
    private var key: UInt32
    private var modifiers: UInt32
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var callback: (() -> Void)?
    private var hotKeyPressed = false
    private static let defaultKey = UInt32(kVK_ANSI_V)
    private static let defaultModifiers = UInt32(optionKey | cmdKey)

    init() {
        let defaults = UserDefaults.standard
        key = defaults.object(forKey: "hotKey") == nil ? Self.defaultKey : UInt32(defaults.integer(forKey: "hotKey"))
        modifiers = defaults.object(forKey: "hotKeyModifiers") == nil
            ? Self.defaultModifiers : UInt32(defaults.integer(forKey: "hotKeyModifiers"))
        title = defaults.string(forKey: "hotKeyTitle") ?? "⌥⌘V"
    }

    func install(callback: @escaping () -> Void) {
        self.callback = callback
        let types = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))
        ]
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            let shortcut = Unmanaged<Shortcut>.fromOpaque(context).takeUnretainedValue()
            let isRelease = GetEventKind(event) == UInt32(kEventHotKeyReleased)
            MainActor.assumeIsolated {
                if isRelease {
                    shortcut.hotKeyPressed = false
                } else if !shortcut.hotKeyPressed {
                    shortcut.hotKeyPressed = true
                    shortcut.callback?()
                }
            }
            return noErr
        }, types.count, types, Unmanaged.passUnretained(self).toOpaque(), &handler)
        if status != noErr {
            error = "无法启动快捷键监听。"
        } else {
            error = registrationError(register(key, modifiers))
        }
    }

    func set(from event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard !flags.intersection([.command, .option, .control]).isEmpty,
              !modifierKeyCodes.contains(event.keyCode),
              let label = keyLabel(event) else {
            error = "请使用包含 Control、Option 或 Command 的组合键。"
            return
        }
        var value: UInt32 = 0
        var prefix = ""
        for (flag, carbon, glyph) in [
            (NSEvent.ModifierFlags.control, controlKey, "⌃"), (.option, optionKey, "⌥"),
            (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘")
        ] where flags.contains(flag) {
            value |= UInt32(carbon)
            prefix += glyph
        }
        update(UInt32(event.keyCode), value, prefix + label)
    }

    func reset() { update(Self.defaultKey, Self.defaultModifiers, "⌥⌘V") }

    private func update(_ key: UInt32, _ modifiers: UInt32, _ title: String) {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
        guard handler != nil else { return }
        if let failure = registrationError(register(key, modifiers)) {
            _ = register(self.key, self.modifiers)
            error = failure
            return
        }
        self.key = key
        self.modifiers = modifiers
        self.title = title
        error = nil
        UserDefaults.standard.set(Int(key), forKey: "hotKey")
        UserDefaults.standard.set(Int(modifiers), forKey: "hotKeyModifiers")
        UserDefaults.standard.set(title, forKey: "hotKeyTitle")
    }

    private func register(_ key: UInt32, _ modifiers: UInt32) -> OSStatus {
        hotKeyPressed = false
        let id = EventHotKeyID(signature: 0x4B697465, id: 1)
        return RegisterEventHotKey(key, modifiers, id, GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &hotKey)
    }

    private func registrationError(_ status: OSStatus) -> String? {
        if status == noErr { return nil }
        if status == OSStatus(eventHotKeyExistsErr) { return "这个快捷键已被其他应用占用。请退出占用它的应用或更换组合键。" }
        return "这个快捷键不可用，请试试其他组合键。"
    }

    private let modifierKeyCodes: Set<UInt16> = [54, 55, 56, 57, 58, 59, 60, 61, 62, 63]

    private func keyLabel(_ event: NSEvent) -> String? {
        switch Int(event.keyCode) {
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Delete: return "⌫"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        default:
            guard let text = event.charactersIgnoringModifiers,
                  !text.isEmpty, text.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) && $0.value < 0xF700 }) else { return nil }
            return text.uppercased()
        }
    }
}
