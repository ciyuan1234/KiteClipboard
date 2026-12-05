import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark

    static let key = "appearance"
    static var saved: Self {
        UserDefaults.standard.string(forKey: key).flatMap(Self.init(rawValue:)) ?? .system
    }

    var id: Self { self }

    var label: String {
        switch self {
        case .system: "跟随系统"
        case .light: "浅色"
        case .dark: "深色"
        }
    }

    @MainActor func apply() {
        switch self {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

struct SettingsView: View {
    @ObservedObject var store: ClipboardStore
    @ObservedObject var shortcut: Shortcut
    @State private var recording = false
    @State private var keyMonitor: Any?
    @State private var confirmClear = false

    @AppStorage(AppAppearance.key) private var appearance: AppAppearance = .system
    @State private var tab = Tab.general
    @State private var loginStatus = SMAppService.Status.notRegistered
    @State private var loginError: String?

    private enum Tab { case general, shortcuts, privacy }

    var body: some View {
        TabView(selection: $tab) {
            general
                .tabItem { Label("通用", systemImage: "gearshape") }
                .tag(Tab.general)
            keyBindings
                .tabItem { Label("快捷键", systemImage: "keyboard") }
                .tag(Tab.shortcuts)
            privacy
                .tabItem { Label("隐私", systemImage: "lock") }
                .tag(Tab.privacy)
        }
        .frame(width: 538, height: 360)
        .onAppear(perform: refreshLoginStatus)
        .onChange(of: appearance) { _, value in value.apply() }
        .onChange(of: tab) { _, _ in stopRecording() }
        .onDisappear(perform: stopRecording)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshLoginStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in
            stopRecording()
        }
        .alert("清空剪贴板历史？", isPresented: $confirmClear) {
            Button("取消", role: .cancel) {}
            Button("清空", role: .destructive) { store.clearHistory() }
        } message: {
            Text("本机保存的历史和当前整理内容会被删除。")
        }
    }

    private var general: some View {
        Form {
            Section("外观") {
                LabeledContent("应用外观") {
                    SwiftUI.Picker("应用外观", selection: $appearance) {
                        ForEach(AppAppearance.allCases) { item in Text(item.label).tag(item) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 240)
                }
            }
            Section("启动") {
                Toggle("登录时打开 KiteClipboard", isOn: Binding(
                    get: { loginStatus == .enabled || loginStatus == .requiresApproval },
                    set: setLaunchAtLogin
                ))
                if loginStatus == .requiresApproval {
                    Button("打开登录项设置", action: SMAppService.openSystemSettingsLoginItems)
                }
                if let loginError {
                    Text(loginError).font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("历史") {
                SwiftUI.Picker("保留最近", selection: Binding(get: { store.historyLimit }, set: store.setHistoryLimit)) {
                    ForEach(ClipboardStore.historyLimits, id: \.self) { limit in Text("\(limit) 项").tag(limit) }
                }
                Text("调整上限后，下次新增记录时会移除超出的旧条目。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var keyBindings: some View {
        Form {
            Section {
                LabeledContent("打开快捷面板") {
                    HStack {
                        Text(shortcut.title).monospaced()
                        Button(recording ? "按下组合键…" : "更改") {
                            if recording { stopRecording() } else { startRecording() }
                        }
                        Button("恢复默认") {
                            stopRecording()
                            shortcut.reset()
                        }
                    }
                }
                if let error = shortcut.error {
                    Text(error).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var privacy: some View {
        Form {
            Section("剪贴板") {
                Toggle("自动记录文本、链接和图片", isOn: Binding(
                    get: { !store.isPaused },
                    set: { enabled in
                        if enabled != !store.isPaused { store.toggleCapture() }
                    }
                ))
                Text("剪贴板历史仅保存在本机。")
                    .font(.caption).foregroundStyle(.secondary)
                if !store.isPaused && store.accessDenied {
                    Label("在系统设置的「隐私与安全性」中允许 KiteClipboard 访问剪贴板。", systemImage: "lock")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("排除的应用") {
                LabeledContent("忽略来自指定应用的复制") {
                    Button("添加应用…", action: selectApplication)
                }
                ForEach(store.excludedApps) { app in
                    HStack {
                        Text(app.name)
                        Spacer()
                        Button("移除") { store.include(app.id) }
                            .accessibilityLabel("移除 \(app.name)")
                    }
                }
            }
            Section("本地数据") {
                Button("清空历史…", role: .destructive) { confirmClear = true }
                    .disabled(store.history.isEmpty && store.composition.items.isEmpty)
            }
        }
        .formStyle(.grouped)
    }

    private func refreshLoginStatus() {
        loginStatus = SMAppService.mainApp.status
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = "无法更新登录项。请确认应用位于「应用程序」文件夹。"
        }
        refreshLoginStatus()
    }

    private func startRecording() {
        recording = true
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard !event.isARepeat else { return nil }
            if event.keyCode != 53 { shortcut.set(from: event) }
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        recording = false
    }

    private func selectApplication() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard let window = NSApp.keyWindow else { return }
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url, let bundle = Bundle(url: url),
                  let id = bundle.bundleIdentifier else { return }
            let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                ?? FileManager.default.displayName(atPath: url.path)
            store.exclude(ExcludedApp(id: id, name: name))
        }
    }
}
