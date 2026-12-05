import XCTest
@testable import KiteClipboard

final class CompositionTests: XCTestCase {
    func testOutputUsesSelectionOrderInsteadOfHistoryOrder() {
        let first = clip("first")
        let second = clip("second")
        let third = clip("third")
        var composition = Composition()
        composition.toggle(third)
        composition.toggle(first)
        composition.toggle(second)
        XCTAssertEqual(composition.text, "third\nfirst\nsecond")

        composition.move(third.id, to: second.id)
        composition.toggle(first)
        XCTAssertEqual(composition.text, "second\nthird")
    }

    func testMarkdownKeepsMultilineClipboardContentAndIndentation() {
        let item = clip("error\r\n    detail\n\nnext")
        XCTAssertEqual(OutputFormat.lines.render([item]), item.text)
        XCTAssertEqual(OutputFormat.markdown.render([item, clip("链接")]),
                       "- error\r\n      detail\n  \n  next\n- 链接")
    }

    func testEditedPreviewIsTheCopiedOutput() {
        let item = clip("original")
        var composition = Composition(items: [item], format: .markdown)
        composition.editedText = "- edited title"
        XCTAssertEqual(composition.text, "- edited title")
        XCTAssertEqual(composition.generatedText, "- original")
        XCTAssertEqual(composition.items.first?.text, "original")
    }

    private func clip(_ text: String) -> Clip {
        Clip(text: text, date: .now, source: nil, isLink: false)
    }
}
