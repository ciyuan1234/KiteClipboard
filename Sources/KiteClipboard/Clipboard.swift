import AppKit
import CryptoKit
import ImageIO
import SwiftUI

struct ClipboardImage: Codable, Equatable {
    enum Format: String, CaseIterable, Codable {
        case png = "public.png"
        case tiff = "public.tiff"
        case jpeg = "public.jpeg"

        var pasteboardType: NSPasteboard.PasteboardType { .init(rawValue: rawValue) }
    }

    let format: Format
    let width: Int
    let height: Int
    let byteCount: Int
    let digest: Data

    var dimensions: String { "\(width) × \(height)" }

    init?(data: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?,
              let format = Format(rawValue: type),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int, width > 0,
              let height = properties[kCGImagePropertyPixelHeight] as? Int, height > 0 else { return nil }
        self.format = format
        self.width = width
        self.height = height
        byteCount = data.count
        digest = Data(SHA256.hash(data: data))
    }
}

struct Clip: Identifiable, Codable, Equatable {
    var id = UUID()
    let text: String
    let date: Date
    let source: String?
    let isLink: Bool
    var image: ClipboardImage? = nil

    var title: String {
        if let image { return "图片 · \(image.dimensions)" }
        let firstLine = text.split(whereSeparator: \.isNewline).first
        return firstLine.map { String($0.prefix(120)) } ?? "空白文本"
    }
}

enum OutputFormat: String, CaseIterable, Identifiable {
    case lines = "逐行文本"
    case markdown = "Markdown 列表"

    var id: Self { self }

    func render(_ clips: [Clip]) -> String {
        clips.map { clip in
            switch self {
            case .lines:
                return clip.text
            case .markdown:
                // Indent continuation lines so they belong to the same list item.
                var output = "- "
                for character in clip.text {
                    output.append(character)
                    if character.isNewline { output += "  " }
                }
                return output
            }
        }.joined(separator: "\n")
    }
}

struct Composition {
    var items: [Clip] = []
    var format: OutputFormat = .lines
    var editedText: String?

    var generatedText: String { format.render(items) }
    var text: String { editedText ?? generatedText }

    mutating func toggle(_ clip: Clip) {
        guard clip.image == nil else { return }
        if let index = items.firstIndex(where: { $0.id == clip.id }) {
            items.remove(at: index)
        } else {
            items.append(clip)
        }
    }

    mutating func move(_ id: Clip.ID, to destination: Clip.ID) {
        guard let from = items.firstIndex(where: { $0.id == id }),
              let to = items.firstIndex(where: { $0.id == destination }),
              from != to else { return }
        items.insert(items.remove(at: from), at: to)
    }
}

struct ExcludedApp: Codable, Identifiable {
    let id: String
    let name: String
}

enum CaptureIssue: String {
    case unavailable = "未能读取最近一次复制。请确认 macOS 已允许剪贴板访问。"
    case unsupported = "最近一次复制没有可记录的文本、链接或图片。"
    case excluded = "最近一次复制来自排除的应用或属于受保护的内容。"
    case tooLarge = "最近一次复制超过 64 KB，未保存。"
    case imageTooLarge = "最近一次复制的图片超过 32 MB，未保存。"
}

protocol ClipboardPasteboard {
    var changeCount: Int { get }
    var types: [NSPasteboard.PasteboardType]? { get }
    var deniesAccess: Bool { get }
    @discardableResult func clearContents() -> Int
    func setString(_ string: String, forType dataType: NSPasteboard.PasteboardType) -> Bool
    func string(forType dataType: NSPasteboard.PasteboardType) -> String?
    func data(forType dataType: NSPasteboard.PasteboardType) -> Data?
    func writeImage(_ data: Data, type: NSPasteboard.PasteboardType) -> Bool
}

extension NSPasteboard: ClipboardPasteboard {
    func writeImage(_ data: Data, type: PasteboardType) -> Bool {
        let item = NSPasteboardItem()
        guard item.setData(data, forType: type) else { return false }
        clearContents()
        return writeObjects([item])
    }

    var deniesAccess: Bool {
        if #available(macOS 15.4, *) { return accessBehavior == .alwaysDeny }
        return false
    }
}

@MainActor
final class ClipboardStore: ObservableObject {
    static let historyLimits = [100, 300, 500, 1_000]
    private static let maxImageBytes = 32 * 1_024 * 1_024
    private static let imageStorageBudget = 512 * 1_024 * 1_024
    @Published private(set) var history: [Clip] = []
    @Published private(set) var isPaused: Bool
    @Published private(set) var historyLimit: Int
    @Published private(set) var excludedApps: [ExcludedApp] = []
    @Published private(set) var accessDenied = false
    @Published private(set) var storageError = false
    @Published private(set) var captureIssue: CaptureIssue?
    @Published var composition = Composition()

    private let board: any ClipboardPasteboard
    private let preferences: UserDefaults
    private let file: URL
    private var seenChange: Int
    private var timer: Timer?
    private var retiredImageIDs = Set<Clip.ID>()
    private let previews = NSCache<NSString, NSImage>()
    private var imagesDirectory: URL { file.deletingLastPathComponent().appending(path: "images", directoryHint: .isDirectory) }
    private let ignoredTypes = Set([
        "org.nspasteboard.ConcealedType", "org.nspasteboard.TransientType",
        "org.nspasteboard.AutoGeneratedType", "com.agilebits.onepassword"
    ])
    private let defaultExcluded = Set(["com.1password.1password", "com.agilebits.onepassword7", "com.apple.Passwords"])

    init(board: any ClipboardPasteboard = NSPasteboard.general, preferences: UserDefaults = .standard,
         file: URL = URL.applicationSupportDirectory.appending(path: "KiteClipboard/history.json")) {
        self.board = board
        self.preferences = preferences
        self.file = file
        previews.totalCostLimit = 48 * 1_024 * 1_024
        seenChange = board.changeCount
        isPaused = !preferences.bool(forKey: "captureEnabled")
        let configuredLimit = preferences.integer(forKey: "historyLimit")
        historyLimit = Self.historyLimits.contains(configuredLimit) ? configuredLimit : 300
        if let data = preferences.data(forKey: "excludedApplications"),
           let apps = try? JSONDecoder().decode([ExcludedApp].self, from: data) {
            excludedApps = apps
        }
        if FileManager.default.fileExists(atPath: file.path) {
            do {
                history = try JSONDecoder().decode([Clip].self, from: Data(contentsOf: file))
            } catch {
                storageError = true
            }
        }
    }

    func start() {
        refreshPermission()
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.capturePendingCopy(from: NSWorkspace.shared.frontmostApplication)
            }
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func toggleCapture() {
        seenChange = board.changeCount
        captureIssue = nil
        isPaused.toggle()
        preferences.set(!isPaused, forKey: "captureEnabled")
        refreshPermission()
    }

    func setHistoryLimit(_ limit: Int) {
        guard Self.historyLimits.contains(limit), historyLimit != limit else { return }
        historyLimit = limit
        preferences.set(limit, forKey: "historyLimit")
    }

    func filteredHistory(_ query: String) -> [Clip] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return history }
        return history.filter {
            ($0.image == nil ? $0.text : $0.title).localizedStandardContains(query)
                || ($0.source?.localizedStandardContains(query) ?? false)
        }
    }

    func copy(_ clip: Clip) -> Bool {
        guard let image = clip.image else { return copy(clip.text) }
        guard let data = try? Data(contentsOf: imageURL(clip.id), options: .mappedIfSafe) else { return false }
        let written = board.writeImage(data, type: image.format.pasteboardType)
        seenChange = board.changeCount
        return written
    }

    var pasteboardChangeCount: Int { board.changeCount }
    var lastWrittenChangeCount: Int { seenChange }

    func previewImage(_ clip: Clip, maxPixels: Int) -> NSImage? {
        guard clip.image != nil else { return nil }
        let key = "\(clip.id)-\(maxPixels)" as NSString
        if let preview = previews.object(forKey: key) { return preview }
        guard let source = CGImageSourceCreateWithURL(imageURL(clip.id) as CFURL, nil),
              let bitmap = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels
              ] as CFDictionary) else { return nil }
        let preview = NSImage(cgImage: bitmap, size: NSSize(width: bitmap.width, height: bitmap.height))
        previews.setObject(preview, forKey: key, cost: bitmap.bytesPerRow * bitmap.height)
        return preview
    }

    func copy(_ text: String) -> Bool {
        board.clearContents()
        let written = board.setString(text, forType: .string)
        seenChange = board.changeCount
        return written
    }

    func clearHistory() {
        replaceHistory(with: [])
        composition = Composition()
        persist()
    }

    func exclude(_ app: ExcludedApp) {
        guard !excludedApps.contains(where: { $0.id == app.id }) else { return }
        excludedApps.append(app)
        saveExclusions()
    }

    func include(_ id: String) {
        excludedApps.removeAll { $0.id == id }
        saveExclusions()
    }

    private func saveExclusions() {
        if let data = try? JSONEncoder().encode(excludedApps) {
            preferences.set(data, forKey: "excludedApplications")
        }
    }

    private func refreshPermission() {
        let denied = board.deniesAccess
        if accessDenied != denied { accessDenied = denied }
    }

    func capturePendingCopy(from app: NSRunningApplication?) {
        refreshPermission()
        let change = board.changeCount
        guard change != seenChange else { return }
        seenChange = change
        guard !isPaused, !accessDenied else { return }
        // macOS does not identify the writer; the frontmost application is a best-effort attribution.
        if let id = app?.bundleIdentifier,
           defaultExcluded.contains(id) || excludedApps.contains(where: { $0.id == id }) {
            captureIssue = .excluded
            return
        }
        guard let types = board.types, !types.isEmpty else {
            refreshPermission()
            captureIssue = .unavailable
            return
        }
        if types.contains(where: { ignoredTypes.contains($0.rawValue) }) {
            captureIssue = .excluded
            return
        }
        guard !types.contains(.fileURL) else {
            captureIssue = .unsupported
            return
        }
        let imageTypes = ClipboardImage.Format.allCases.map(\.pasteboardType).filter(types.contains)
        if !imageTypes.isEmpty, captureImage(types: imageTypes, change: change, source: app?.localizedName) { return }
        guard types.contains(.string) || types.contains(.URL) else {
            if imageTypes.isEmpty { captureIssue = .unsupported }
            return
        }
        guard let text = board.string(forType: .string) ?? board.string(forType: .URL),
              board.changeCount == change else {
            refreshPermission()
            captureIssue = .unavailable
            return
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            captureIssue = .unsupported
            return
        }
        guard text.utf8.count <= 64_000 else {
            captureIssue = .tooLarge
            return
        }

        let scheme = URLComponents(string: text)?.scheme?.lowercased()
        let isLink = !text.contains(where: \.isWhitespace) && (scheme == "http" || scheme == "https")
        let existing = history.first { $0.image == nil && $0.text == text }
        let clip = Clip(id: existing?.id ?? UUID(), text: text, date: .now,
                        source: app?.localizedName, isLink: isLink)
        record(clip)
    }

    private func captureImage(types: [NSPasteboard.PasteboardType], change: Int, source: String?) -> Bool {
        var tooLarge = false
        for type in types {
            let data = board.data(forType: type)
            guard board.changeCount == change else { return true }
            guard let data else { continue }
            guard data.count <= Self.maxImageBytes else {
                tooLarge = true
                continue
            }
            guard let image = ClipboardImage(data: data) else { continue }
            let existing = history.first { $0.image?.digest == image.digest }
            let clip = Clip(id: existing?.id ?? UUID(), text: "", date: .now, source: source, isLink: false, image: image)
            do {
                let url = imageURL(clip.id)
                if !FileManager.default.fileExists(atPath: url.path) {
                    try FileManager.default.createDirectory(at: imagesDirectory, withIntermediateDirectories: true)
                    try data.write(to: url, options: .atomic)
                }
            } catch {
                storageError = true
                return true
            }
            record(clip)
            return true
        }
        refreshPermission()
        captureIssue = tooLarge ? .imageTooLarge : .unavailable
        return false
    }

    private func record(_ clip: Clip) {
        var imageBytesLeft = Self.imageStorageBudget
        let ordered = [clip] + history.filter { $0.id != clip.id }
        var retained: [Clip] = []
        for entry in ordered {
            if let image = entry.image {
                guard image.byteCount <= imageBytesLeft else { continue }
                imageBytesLeft -= image.byteCount
            }
            retained.append(entry)
            if retained.count == historyLimit { break }
        }
        replaceHistory(with: retained)
        captureIssue = nil
        persist()
    }

    private func imageURL(_ id: Clip.ID) -> URL {
        imagesDirectory.appending(path: "\(id.uuidString).image")
    }

    private func replaceHistory(with clips: [Clip]) {
        let retained = Set(clips.map(\.id))
        retiredImageIDs.formUnion(history.filter { $0.image != nil && !retained.contains($0.id) }.map(\.id))
        retiredImageIDs.subtract(retained)
        if !retiredImageIDs.isEmpty { previews.removeAllObjects() }
        history = clips
    }

    private func persist() {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try JSONEncoder().encode(history).write(to: file, options: .atomic)
            for id in Array(retiredImageIDs) {
                let url = imageURL(id)
                if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
                retiredImageIDs.remove(id)
            }
            storageError = false
        } catch {
            storageError = true
        }
    }
}
