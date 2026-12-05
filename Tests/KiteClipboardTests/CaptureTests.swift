import AppKit
import XCTest
@testable import KiteClipboard

final class CaptureTests: XCTestCase {
    @MainActor
    func testImageRoundTripPersistsOriginalBytesAndClearsLocalFile() async throws {
        let name = "KiteClipboardTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let directory = FileManager.default.temporaryDirectory.appending(path: name)
        let file = directory.appending(path: "history.json")
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: directory)
        }
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 5, pixelsHigh: 4,
                                                    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let bytes = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let board = TestPasteboard()
        let store = ClipboardStore(board: board, preferences: defaults, file: file)
        store.toggleCapture()

        XCTAssertTrue(board.writeImage(bytes, type: .png))
        XCTAssertTrue(board.setString("image fallback", forType: .string))
        store.capturePendingCopy(from: nil)
        XCTAssertTrue(board.writeImage(bytes, type: .png))
        store.capturePendingCopy(from: nil)
        XCTAssertEqual(store.history.count, 1)

        let relaunched = ClipboardStore(board: board, preferences: defaults, file: file)
        let clip = try XCTUnwrap(relaunched.history.first)
        XCTAssertEqual(clip.image?.dimensions, "5 × 4")
        XCTAssertNotNil(relaunched.previewImage(clip, maxPixels: 64))
        var composition = Composition()
        composition.toggle(clip)
        XCTAssertTrue(composition.items.isEmpty)

        XCTAssertTrue(relaunched.copy(clip))
        XCTAssertEqual(board.data(forType: .png), bytes)
        XCTAssertNil(board.string(forType: .string))
        relaunched.capturePendingCopy(from: nil)
        XCTAssertEqual(relaunched.history.count, 1)

        relaunched.clearHistory()
        let images = try FileManager.default.contentsOfDirectory(atPath: directory.appending(path: "images").path)
        XCTAssertTrue(images.isEmpty)
    }

    @MainActor
    func testImmediateCaptureRecordsNewCopyExactlyOnce() async throws {
        let name = "KiteClipboardTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let board = TestPasteboard()
        let file = FileManager.default.temporaryDirectory.appending(path: name).appending(path: "history.json")
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
        }
        let store = ClipboardStore(board: board, preferences: defaults, file: file)

        board.clearContents()
        XCTAssertTrue(board.setString("previous copy", forType: .string))
        store.toggleCapture()
        store.capturePendingCopy(from: nil)
        XCTAssertTrue(store.history.isEmpty)

        board.clearContents()
        XCTAssertTrue(board.setString("Kite 测试", forType: .string))
        store.capturePendingCopy(from: nil)
        store.capturePendingCopy(from: nil)
        XCTAssertEqual(store.history.map(\.text), ["Kite 测试"])

        XCTAssertTrue(store.copy("assembled result"))
        store.capturePendingCopy(from: nil)
        XCTAssertEqual(store.history.map(\.text), ["Kite 测试"])
        let saved = try JSONDecoder().decode([Clip].self, from: Data(contentsOf: file))
        XCTAssertEqual(saved.map(\.text), ["Kite 测试"])
    }

    @MainActor
    func testLowerHistoryLimitAppliesOnNextCopyAndSurvivesRelaunch() async throws {
        let name = "KiteClipboardTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let directory = FileManager.default.temporaryDirectory.appending(path: name)
        let file = directory.appending(path: "history.json")
        defer {
            defaults.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: directory)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let clips = (0..<101).map { Clip(text: "Item \($0)", date: .now, source: nil, isLink: false) }
        try JSONEncoder().encode(clips).write(to: file)

        let board = TestPasteboard()
        let original = ClipboardStore(board: board, preferences: defaults, file: file)
        original.setHistoryLimit(100)
        XCTAssertEqual(original.history.count, 101)

        let relaunched = ClipboardStore(board: board, preferences: defaults, file: file)
        XCTAssertEqual(relaunched.historyLimit, 100)
        relaunched.toggleCapture()
        board.clearContents()
        XCTAssertTrue(board.setString("Latest", forType: .string))
        relaunched.capturePendingCopy(from: nil)
        XCTAssertEqual(relaunched.history.count, 100)
        XCTAssertEqual(relaunched.history.first?.text, "Latest")
        XCTAssertEqual(relaunched.history.last?.text, "Item 98")
    }
}

private final class TestPasteboard: ClipboardPasteboard {
    private(set) var changeCount = 0
    private var strings: [NSPasteboard.PasteboardType: String] = [:]
    private var images: [NSPasteboard.PasteboardType: Data] = [:]
    let deniesAccess = false
    var types: [NSPasteboard.PasteboardType]? { Array(strings.keys) + Array(images.keys) }

    @discardableResult func clearContents() -> Int {
        strings.removeAll()
        images.removeAll()
        changeCount += 1
        return changeCount
    }

    func setString(_ string: String, forType dataType: NSPasteboard.PasteboardType) -> Bool {
        strings[dataType] = string
        return true
    }

    func string(forType dataType: NSPasteboard.PasteboardType) -> String? { strings[dataType] }

    func data(forType dataType: NSPasteboard.PasteboardType) -> Data? { images[dataType] }

    func writeImage(_ data: Data, type: NSPasteboard.PasteboardType) -> Bool {
        clearContents()
        images[type] = data
        return true
    }
}
