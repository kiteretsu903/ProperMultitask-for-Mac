import CoreGraphics
import Foundation
import XCTest
@testable import TaskbarCore

final class StickyNotesModelTests: XCTestCase {
    func testDocumentValidationAndImportPreserveLocalNotes() throws {
        let id1 = UUID(), id2 = UUID(), id3 = UUID()
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let floatFrame = StickyWindowFrame(x: 120, y: 200, width: 280, height: 320)

        let doc = StickyNotesDocument(notes: [
            StickyNote(id: id1, content: "# First\nBody", color: .yellow, fontSize: 15, floatingFrame: floatFrame, createdAt: date, updatedAt: date),
            StickyNote(id: id2, content: "Second", color: .cyan, createdAt: date, updatedAt: date),
        ])
        let decoded = try StickyNotesDocument.decode(try doc.encode())
        XCTAssertEqual(decoded, doc)

        XCTAssertThrowsError(try StickyNotesDocument.decode(Data(#"{"version":99,"notes":[]}"#.utf8)))
        XCTAssertThrowsError(try StickyNotesDocument(notes: [StickyNote(content: "Bad", fontSize: 4)]).validate())
        XCTAssertThrowsError(try StickyNotesDocument(notes: [StickyNote(id: id1), StickyNote(id: id1)]).validate())
        XCTAssertThrowsError(try StickyNotesDocument(notes: [StickyNote(floatingFrame: .init(x: 0, y: 0, width: 80, height: 300))]).validate())
        XCTAssertThrowsError(try StickyNotesDocument(notes: [StickyNote(floatingFrame: .init(x: .nan, y: 0, width: 260, height: 300))]).validate())

        // Merge skips duplicate IDs; merge and replace both strip foreign floatingFrame coordinates.
        let incoming = StickyNotesDocument(notes: [
            StickyNote(id: id2, content: "Ignored", color: .purple, floatingFrame: floatFrame),
            StickyNote(id: id3, content: "Third", color: .green, floatingFrame: floatFrame),
        ])
        let merged = doc.importing(incoming, mode: .merge)
        XCTAssertEqual(merged.addedCount, 1); XCTAssertEqual(merged.skippedDuplicates, 1)
        XCTAssertEqual(merged.document.notes.map(\.id), [id1, id2, id3])
        XCTAssertEqual(merged.document.notes[1].content, "Second")
        XCTAssertNil(merged.document.notes[2].floatingFrame)

        let replaced = doc.importing(incoming, mode: .replace)
        XCTAssertEqual(replaced.document.notes.map(\.id), [id2, id3])
        XCTAssertNil(replaced.document.notes[0].floatingFrame)
    }

    func testMarkdownEditsAndRangeParsing() {
        let text = "# 标题 🚀\n**粗体** *斜体* _下划线_ foo_bar_baz F*** ~~删除~~ `code`\n> 引用\n- [ ] 待办 [官网](https://example.com) **https://swift.org**"
        let runs = StickyMarkdown.parse(text), ns = text as NSString
        XCTAssertTrue(runs.contains { if case let .checkbox(checked, box) = $0.kind { return !checked && ns.substring(with: box) == "[ ]" }; return false })
        XCTAssertTrue(runs.contains { if case let .link(url) = $0.kind { return url.absoluteString == "https://example.com" && ns.substring(with: $0.range) == "官网" }; return false })

        let wrapped = StickyMarkdown.toggleInlineMarker("**", in: "hello world", selection: NSRange(location: 6, length: 5))
        let wrappedText = ("hello world" as NSString).replacingCharacters(in: wrapped.replacementRange, with: wrapped.replacementText)
        XCTAssertEqual(wrappedText, "hello **world**")
        let unwrapped = StickyMarkdown.toggleInlineMarker("**", in: wrappedText, selection: wrapped.selectedRange)
        XCTAssertEqual((wrappedText as NSString).replacingCharacters(in: unwrapped.replacementRange, with: unwrapped.replacementText), "hello world")

        let boxEdit = StickyMarkdown.toggleCheckbox(atUTF16Index: 3, in: "- [ ] buy milk")
        XCTAssertEqual(("- [ ] buy milk" as NSString).replacingCharacters(in: boxEdit!.replacementRange, with: boxEdit!.replacementText), "- [x] buy milk")
        XCTAssertEqual(StickyMarkdown.handleNewline(in: "1. first", selection: NSRange(location: 8, length: 0))?.replacementText, "\n2. ")
        XCTAssertEqual(StickyMarkdown.handleNewline(in: "- [ ] ", selection: NSRange(location: 6, length: 0))?.replacementText, "")
        XCTAssertNil(StickyMarkdown.handleNewline(in: "\(Int.max). item", selection: NSRange(location: "\(Int.max). item".utf16.count, length: 0)))

        let doc = "# Header\n**bold** *ital* `code`\n- [ ] task https://example.com\n> quote _under_\n1. **ordered**"
        let docNS = doc as NSString, full = StickyMarkdown.parse(doc)
        var offset = 0
        while offset < docNS.length {
            var start = 0, end = 0, contentEnd = 0
            docNS.getLineStart(&start, end: &end, contentsEnd: &contentEnd, for: NSRange(location: offset, length: 0))
            XCTAssertEqual(StickyMarkdown.parse(doc, in: NSRange(location: start, length: 0)), full.filter { $0.range.location >= start && NSMaxRange($0.range) <= contentEnd })
            offset = max(end, offset + 1)
        }
    }

    func testHeightDragReversesAcrossScrollLimitAfterRelease() {
        func layout(_ height: CGFloat) -> StickyStripLayout {
            StickyStripLayout(noteCount: 6, cardSize: .standard, customCardHeight: height,
                              availableWidth: 1424, availableHeight: 823)
        }
        for (height, distance): (CGFloat, CGFloat) in [(304, 80), (344, -80)] {
            let start = layout(height)
            let resized = layout(start.cardHeight(afterDraggingBy: distance))
            XCTAssertNotEqual(resized.needsVerticalScroll, start.needsVerticalScroll)
            XCTAssertEqual(layout(resized.cardHeight(afterDraggingBy: -distance)), start)
        }
    }
}
