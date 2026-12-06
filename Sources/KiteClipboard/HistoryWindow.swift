import AppKit
import Combine
import SwiftUI

@MainActor
final class HistoryWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSSearchFieldDelegate {
    private enum Page { case history, settings }

    private let model: HistoryPresentation
    private let shortcut: Shortcut
    private let settingsNavigation = SettingsNavigation()
    private let split = NSSplitViewController()
    private lazy var settingsSplit = makeSettingsSplit()
    private var page = Page.history
    private let openQuickPicker: () -> Void
    private var subscriptions = Set<AnyCancellable>()
    private var keyMonitor: Any?
    private var sidebarCollapsedForWidth = false
    private var searchItem: NSSearchToolbarItem?
    private weak var categoryTitle: NSTextField?

    private let categoryID = NSToolbarItem.Identifier("HistoryCategory")
    private let searchID = NSToolbarItem.Identifier("HistorySearch")
    private let searchFieldID = NSToolbarItem.Identifier("HistorySearchField")
    private let listDividerID = NSToolbarItem.Identifier("HistoryListDivider")
    private let openLinkID = NSToolbarItem.Identifier("HistoryOpenLink")
    private let copyID = NSToolbarItem.Identifier("HistoryCopy")
    private let organizeID = NSToolbarItem.Identifier("HistoryOrganize")
    private let quickID = NSToolbarItem.Identifier("HistoryQuickPicker")
    private let settingsID = NSToolbarItem.Identifier("HistorySettings")
    private let returnID = NSToolbarItem.Identifier("SettingsReturnToHistory")
    private let settingsTitleID = NSToolbarItem.Identifier("SettingsTitle")

    init(store: ClipboardStore, shortcut: Shortcut, openQuickPicker: @escaping () -> Void) {
        model = HistoryPresentation(store: store)
        self.shortcut = shortcut
        self.openQuickPicker = openQuickPicker

        let window = NSWindow(contentViewController: split)
        super.init(window: window)
        configureSplit(store: store)
        configureWindow(window)

        model.$category.sink { [weak self] category in
            guard let self, self.page == .history else { return }
            self.categoryTitle?.stringValue = category.rawValue
        }.store(in: &subscriptions)
        settingsNavigation.$section.sink { [weak self] section in
            guard let self, self.page == .settings else { return }
            self.categoryTitle?.stringValue = section.rawValue
        }.store(in: &subscriptions)
        model.$selection.receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.updateDetailActions()
        }.store(in: &subscriptions)
        model.$copiedID.receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.updateDetailActions()
        }.store(in: &subscriptions)
        model.$isOrganizing.receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.updateDetailActions()
        }.store(in: &subscriptions)
        store.$history.receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.model.reconcileSelection()
            self?.updateDetailActions()
        }.store(in: &subscriptions)

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleKey(event)
        }
    }

    required init?(coder: NSCoder) { nil }

    private func configureSplit(store: ClipboardStore) {
        split.splitView.isVertical = true
        split.splitView.dividerStyle = .thin
        split.minimumThicknessForInlineSidebars = 740

        let categories = NSHostingController(rootView: HistorySidebar(model: model))
        categories.sizingOptions = []
        addSidebar(categories, to: split)

        let history = NSHostingController(rootView: HistoryList(model: model, store: store) { [weak self] in
            self?.showPreferences(section: .privacy)
        })
        history.sizingOptions = []
        let list = NSSplitViewItem(contentListWithViewController: history)
        list.minimumThickness = 280
        list.maximumThickness = 340
        list.preferredThicknessFraction = 0.33
        list.holdingPriority = .init(rawValue: 255)
        split.addSplitViewItem(list)

        let preview = NSHostingController(rootView: HistoryDetail(model: model, store: store))
        preview.sizingOptions = []
        let detail = NSSplitViewItem(viewController: preview)
        detail.minimumThickness = 280
        split.addSplitViewItem(detail)
    }

    private func makeSettingsSplit() -> NSSplitViewController {
        let split = NSSplitViewController()
        split.splitView.isVertical = true
        split.splitView.dividerStyle = .thin
        let categories = NSHostingController(rootView: SettingsSidebar(navigation: settingsNavigation))
        categories.sizingOptions = []
        addSidebar(categories, to: split)

        let settings = NSHostingController(rootView: SettingsView(
            store: model.store, shortcut: shortcut, navigation: settingsNavigation
        ))
        settings.sizingOptions = []
        let detail = NSSplitViewItem(viewController: settings)
        detail.minimumThickness = 390
        split.addSplitViewItem(detail)
        return split
    }

    private func addSidebar(_ controller: NSViewController, to split: NSSplitViewController) {
        let sidebar = NSSplitViewItem(sidebarWithViewController: controller)
        sidebar.minimumThickness = 160
        sidebar.maximumThickness = 180
        sidebar.preferredThicknessFraction = 0.18
        sidebar.holdingPriority = .init(rawValue: 260)
        sidebar.collapseBehavior = .preferResizingSiblingsWithFixedSplitView
        sidebar.canCollapseFromWindowResize = true
        split.addSplitViewItem(sidebar)
    }

    private func configureWindow(_ window: NSWindow) {
        window.title = "KiteClipboard"
        window.delegate = self
        window.titleVisibility = .hidden
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.toolbarStyle = .unified
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 580, height: 370)
        window.setContentSize(NSSize(width: 960, height: 570))

        installToolbar(on: window)

        window.center()
        window.setFrameAutosaveName("KiteClipboard.History")
    }

    private func installToolbar(on window: NSWindow) {
        let toolbar = NSToolbar(identifier: page == .history ? "KiteClipboard.History" : "KiteClipboard.Preferences")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
    }

    @objc func showHistoryPage() { navigate(to: .history) }

    func showPreferences(section: SettingsNavigation.Section? = nil) {
        if let section { settingsNavigation.section = section }
        navigate(to: .settings)
    }

    private func navigate(to destination: Page) {
        guard let window, page != destination else { return }
        page = destination
        let frame = window.frame
        window.makeFirstResponder(nil)
        window.toolbar = nil
        searchItem = nil
        categoryTitle = nil
        window.contentViewController = destination == .history ? split : settingsSplit
        installToolbar(on: window)
        if window.frame != frame { window.setFrame(frame, display: true) }
        if destination == .history {
            fitSidebar(to: frame.width)
            updateDetailActions()
        }
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        if page == .settings {
            return [.toggleSidebar, .sidebarTrackingSeparator, returnID, settingsTitleID, .flexibleSpace, quickID]
        }
        return [.toggleSidebar, .sidebarTrackingSeparator, categoryID, .flexibleSpace,
                model.query.isEmpty ? searchID : searchFieldID, listDividerID, copyID, organizeID, .flexibleSpace, quickID, settingsID]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [openLinkID, searchFieldID]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id {
        case categoryID, settingsTitleID:
            let item = NSToolbarItem(itemIdentifier: id)
            let label = NSTextField(labelWithString: id == categoryID ? model.category.rawValue : settingsNavigation.section.rawValue)
            label.font = .systemFont(ofSize: 14, weight: .semibold)
            item.label = id == categoryID ? "当前分类" : "设置页面"
            item.view = label
            categoryTitle = label
            return item
        case searchID:
            return iconItem(id, "搜索历史（⌘F）", symbol: "magnifyingglass", action: #selector(beginSearch))
        case searchFieldID:
            let item = NSSearchToolbarItem(itemIdentifier: id)
            let field = NSSearchField()
            field.placeholderString = "搜索历史"
            field.stringValue = model.query
            field.setAccessibilityLabel("搜索历史")
            field.delegate = self
            field.target = self
            field.action = #selector(searchChanged(_:))
            field.sendsSearchStringImmediately = true
            item.searchField = field
            item.preferredWidthForSearchField = 164
            item.label = "搜索历史"
            item.toolTip = "搜索历史（⌘F）"
            searchItem = item
            return item
        case listDividerID:
            return NSTrackingSeparatorToolbarItem(identifier: id, splitView: split.splitView, dividerIndex: 1)
        case copyID:
            let item = iconItem(id, "复制", symbol: "doc.on.doc", action: #selector(copySelection))
            item.title = "复制"
            item.toolTip = "复制所选项目（⌘↩）"
            item.possibleLabels = ["复制", "已复制"]
            item.isBordered = true
            item.autovalidates = false
            if #available(macOS 26, *) {
                item.style = .prominent
                item.backgroundTintColor = NSColor(clipboardAccent)
            }
            return item
        case openLinkID:
            return iconItem(id, "打开链接", symbol: "arrow.up.right.square", action: #selector(openLink))
        case organizeID:
            return iconItem(id, "整理", symbol: "square.stack", action: #selector(toggleOrganizer))
        case quickID:
            return iconItem(id, "快捷面板", symbol: "rectangle.bottomthird.inset.filled", action: #selector(showPicker))
        case settingsID:
            return iconItem(id, "设置", symbol: "gearshape", action: #selector(showSettings))
        case returnID:
            return iconItem(id, "返回历史", symbol: "chevron.left", action: #selector(showHistoryPage))
        default:
            return nil
        }
    }

    private func iconItem(_ id: NSToolbarItem.Identifier, _ label: String, symbol: String,
                          action: Selector) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: id)
        item.label = label
        item.toolTip = label
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        item.target = self
        item.action = action
        return item
    }

    private var selectedLink: URL? {
        guard let clip = model.selected, clip.isLink,
              let link = URL(string: clip.text), link.host != nil,
              ["http", "https"].contains(link.scheme?.lowercased() ?? "") else { return nil }
        return link
    }

    private func updateDetailActions() {
        guard page == .history, let toolbar = window?.toolbar else { return }
        if let organize = toolbar.items.first(where: { $0.itemIdentifier == organizeID }) {
            let title = model.isOrganizing ? "退出整理" : "整理"
            organize.label = title
            organize.toolTip = title
            organize.image = NSImage(systemSymbolName: model.isOrganizing ? "checkmark" : "square.stack",
                                     accessibilityDescription: title)
        }
        guard !model.isOrganizing, let selected = model.selected else {
            for index in toolbar.items.indices.reversed()
            where [copyID, openLinkID].contains(toolbar.items[index].itemIdentifier) {
                toolbar.removeItem(at: index)
            }
            return
        }
        if !toolbar.items.contains(where: { $0.itemIdentifier == copyID }),
           let divider = toolbar.items.firstIndex(where: { $0.itemIdentifier == listDividerID }) {
            toolbar.insertItem(withItemIdentifier: copyID, at: divider + 1)
        }
        if let copy = toolbar.items.first(where: { $0.itemIdentifier == copyID }) {
            let copied = selected.id == model.copiedID
            let title = copied ? "已复制" : "复制"
            copy.title = title
            copy.label = title
            copy.image = NSImage(systemSymbolName: copied ? "checkmark" : "doc.on.doc", accessibilityDescription: title)
        }
        let current = toolbar.items.firstIndex { $0.itemIdentifier == openLinkID }
        if selectedLink == nil, let current {
            toolbar.removeItem(at: current)
        } else if selectedLink != nil, current == nil,
                  let copyIndex = toolbar.items.firstIndex(where: { $0.itemIdentifier == copyID }) {
            toolbar.insertItem(withItemIdentifier: openLinkID, at: copyIndex)
        }
    }

    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        fitSidebar(to: frameSize.width)
        return frameSize
    }

    func windowDidResize(_ notification: Notification) {
        guard let window else { return }
        fitSidebar(to: window.frame.width)
    }

    private func fitSidebar(to width: CGFloat) {
        guard page == .history, let sidebar = split.splitViewItems.first else { return }
        if width < split.minimumThicknessForInlineSidebars, !sidebar.isCollapsed {
            sidebarCollapsedForWidth = true
            sidebar.isCollapsed = true
        } else if width >= split.minimumThicknessForInlineSidebars, sidebarCollapsedForWidth {
            sidebarCollapsedForWidth = false
            sidebar.isCollapsed = false
        }
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSSearchField else { return }
        searchChanged(field)
    }

    @objc private func searchChanged(_ field: NSSearchField) { model.search(field.stringValue) }

    @objc private func beginSearch() {
        if let toolbar = window?.toolbar,
           let index = toolbar.items.firstIndex(where: { $0.itemIdentifier == searchID }) {
            toolbar.removeItem(at: index)
            toolbar.insertItem(withItemIdentifier: searchFieldID, at: index)
        }
        searchItem?.beginSearchInteraction()
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard page == .history, let field = notification.object as? NSSearchField, field.stringValue.isEmpty else { return }
        model.search("")
        DispatchQueue.main.async { [weak self] in self?.collapseSearch() }
    }

    private func collapseSearch() {
        guard page == .history, let toolbar = window?.toolbar, let field = searchItem?.searchField,
              field.currentEditor() == nil, field.stringValue.isEmpty,
              let index = toolbar.items.firstIndex(where: { $0.itemIdentifier == searchFieldID }) else { return }
        toolbar.removeItem(at: index)
        toolbar.insertItem(withItemIdentifier: searchID, at: index)
        searchItem = nil
    }

    private func handleKey(_ event: NSEvent) -> NSEvent? {
        guard page == .history, let window, event.window === window, window.attachedSheet == nil else { return event }
        let modifiers = event.modifierFlags.intersection([.command, .option, .shift, .control])
        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "f" {
            beginSearch()
            return nil
        }
        if modifiers == .command, event.charactersIgnoringModifiers == "\r", !model.isOrganizing, model.selected != nil {
            copySelection()
            return nil
        }
        if modifiers.isEmpty, event.charactersIgnoringModifiers == "\u{1b}", model.selection != nil,
           searchItem?.searchField.currentEditor() == nil {
            model.selection = nil
            return nil
        }
        return event
    }

    @objc private func copySelection() {
        guard model.selected != nil, !model.copySelected(), let window else { return }
        let alert = NSAlert()
        alert.messageText = "无法复制到剪贴板"
        alert.beginSheetModal(for: window)
    }

    @objc private func openLink() {
        if let selectedLink { NSWorkspace.shared.open(selectedLink) }
    }

    @objc private func toggleOrganizer() { model.isOrganizing.toggle() }

    @objc private func showPicker() { openQuickPicker() }
    @objc private func showSettings() { showPreferences() }
}
