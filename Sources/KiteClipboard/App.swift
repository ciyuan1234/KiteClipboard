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
    private var subscriptions = Set<AnyCancellable>()
    private var targetScreen: NSScreen?
    private var preparingPicker = false
    private var finishedLaunching = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppAppearance.saved.apply()
        configureDockIcon()
        configureMenu()
        configureMainMenu()
        session.dismiss = { [weak self] in self?.hidePicker() }
        shortcut.install { [weak self] in self?.togglePicker() }
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.keyCode == UInt16(kVK_Escape),
                  let panel = self.panel, panel.isKeyWindow, panel.attachedSheet == nil,
                  NSApp.modalWindow == nil else { return event }
            if let input = panel.firstResponder as? NSTextInputClient, input.hasMarkedText() { return event }
            self.hidePicker()
            return nil
        }
        store.$composition.map { $0.items.isEmpty }.removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, let panel = self.panel, panel.isVisible else { return }
                self.layout(panel)
            }
        }.store(in: &subscriptions)
        NotificationCenter.default.addObserver(self, selector: #selector(screenChanged),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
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

    func applicationDidResignActive(_ notification: Notification) {
        hidePicker()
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
        guard let panel, panel.isVisible else { return }
        targetScreen = screenAtPointer()
        layout(panel)
    }

    private func togglePicker() {
        if panel?.isVisible == true { hidePicker() }
        else { showPicker() }
    }

    @objc private func showPicker() {
        guard !preparingPicker else { return }
        preparingPicker = true
        defer { preparingPicker = false }
        store.capturePendingCopy(from: NSWorkspace.shared.frontmostApplication)
        targetScreen = screenAtPointer()
        let picker = panel ?? makePanel()
        if !picker.isVisible { session.query = "" }
        layout(picker)
        picker.orderFrontRegardless()
        picker.makeKey()
        session.searchFocus = UUID()
    }

    private func screenAtPointer() -> NSScreen? {
        NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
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
        let hosting = NSHostingView(rootView: Picker(store: store, session: session)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom))
        hosting.sizingOptions = []
        panel.contentView = hosting
        NotificationCenter.default.addObserver(self, selector: #selector(pickerDidResignKey),
                                               name: NSWindow.didResignKeyNotification, object: panel)
        self.panel = panel
        return panel
    }

    @objc private func pickerDidResignKey() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let panel = self.panel, panel.isVisible, !panel.isKeyWindow,
                  panel.attachedSheet == nil, NSApp.modalWindow == nil else { return }
            self.hidePicker()
        }
    }

    private func layout(_ panel: NSPanel) {
        guard let frame = (targetScreen ?? screenAtPointer())?.visibleFrame else { return }
        let visibleCards = min(store.history.count, 4)
        let contentWidth = max(480, CGFloat(visibleCards) * 196 + 22)
        let width = max(100, min(contentWidth, frame.width - 24))
        if session.width != width { session.width = width }
        let extra = store.composition.items.isEmpty ? 0 : PickerSession.organizerHeight + 1
        let height = min(frame.height - 20, PickerSession.stripHeight + extra + 6)
        panel.setFrame(NSRect(x: frame.midX - (width + 6) / 2, y: frame.minY + 10,
                              width: width + 6, height: height), display: true)
    }

    private func hidePicker() {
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
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            guard let context else { return OSStatus(eventNotHandledErr) }
            let shortcut = Unmanaged<Shortcut>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated { shortcut.callback?() }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        if status != noErr || !register(key, modifiers) { error = "快捷键不可用，请重新设置。" }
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
        guard handler != nil, register(key, modifiers) else {
            _ = register(self.key, self.modifiers)
            error = "这个快捷键不可用，请试试其他组合键。"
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

    private func register(_ key: UInt32, _ modifiers: UInt32) -> Bool {
        let id = EventHotKeyID(signature: 0x4B697465, id: 1)
        return RegisterEventHotKey(key, modifiers, id, GetApplicationEventTarget(), 0, &hotKey) == noErr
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
