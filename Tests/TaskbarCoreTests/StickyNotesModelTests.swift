import CoreGraphics
import Foundation
import XCTest
@testable import TaskbarCore

final class StickyNotesModelTests: XCTestCase {
    func testDocumentRoundTripValidationImportAndNoteMetadata() throws {
        let id1 = UUID(), id2 = UUID(), id3 = UUID()
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let floatFrame = StickyWindowFrame(x: 120, y: 200, width: 280, height: 320)

        let doc = StickyNotesDocument(notes: [
            StickyNote(id: id1, content: "# First\nBody", color: .yellow, fontSize: 15, floatingFrame: floatFrame, createdAt: date, updatedAt: date),
            StickyNote(id: id2, content: "Second", color: .cyan, createdAt: date, updatedAt: date),
        ])
        let decoded = try StickyNotesDocument.decode(try doc.encode())
        XCTAssertEqual(decoded, doc)
        XCTAssertEqual(decoded.notes[0].resolvedFontSize(defaultSize: 13), 15)
        XCTAssertEqual(decoded.notes[1].resolvedFontSize(defaultSize: 13), 13)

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

        XCTAssertEqual(StickyNote(content: "\n  # **Project Plan** _draft_ [link](https://example.com)\nmore").derivedTitle, "Project Plan draft link")
        XCTAssertEqual(StickyNote(content: "- [x] Ship stickies").derivedTitle, "Ship stickies")
        XCTAssertEqual(StickyNote(content: "12. Ordered item").derivedTitle, "Ordered item")
        XCTAssertEqual(StickyNote(content: "  \n\t ").derivedTitle, L10n.tr("New Sticky"))
        XCTAssertNil(StickyNote(content: "Intro\u{000C}- [x] Done").todoProgress)

        let tasks = StickyNote(content: "# **Launch Checklist**\n- [ ] Task A\n- [X] Task B\nCall Alice")
        XCTAssertEqual(tasks.todoProgress, StickyTodoProgress(completed: 1, total: 2))
    }

    func testMarkdownParsingTogglesNewlineAndRangeScopedParity() {
        let text = "# 标题 🚀\n**粗体** *斜体* _下划线_ foo_bar_baz F*** ~~删除~~ `code`\n> 引用\n- [ ] 待办 [官网](https://example.com) **https://swift.org**"
        let runs = StickyMarkdown.parse(text), ns = text as NSString
        XCTAssertTrue(runs.contains { if case .heading(1) = $0.kind { return true }; return false })
        XCTAssertTrue(runs.contains { $0.kind == .bold && ns.substring(with: $0.range) == "粗体" })
        XCTAssertTrue(runs.contains { $0.kind == .italic && ns.substring(with: $0.range) == "斜体" })
        XCTAssertTrue(runs.contains { $0.kind == .italic && ns.substring(with: $0.range) == "下划线" })
        XCTAssertFalse(runs.contains { $0.kind == .italic && ns.substring(with: $0.range) == "bar" })
        XCTAssertFalse(runs.contains { ($0.kind == .bold || $0.kind == .italic) && ns.substring(with: $0.range).contains("F") })
        XCTAssertTrue(runs.contains { $0.kind == .blockquote })
        XCTAssertTrue(runs.contains { $0.kind == .strikethrough && ns.substring(with: $0.range) == "删除" })
        XCTAssertTrue(runs.contains { $0.kind == .inlineCode && ns.substring(with: $0.range) == "code" })
        XCTAssertTrue(runs.contains { if case let .checkbox(checked, box) = $0.kind { return !checked && ns.substring(with: box) == "[ ]" }; return false })
        XCTAssertTrue(runs.contains { if case let .link(url) = $0.kind { return url.absoluteString == "https://example.com" && ns.substring(with: $0.range) == "官网" }; return false })
        XCTAssertTrue(runs.contains { if case let .link(url) = $0.kind { return url.absoluteString == "https://swift.org" }; return false })

        let wrapped = StickyMarkdown.toggleInlineMarker("**", in: "hello world", selection: NSRange(location: 6, length: 5))
        let wrappedText = ("hello world" as NSString).replacingCharacters(in: wrapped.replacementRange, with: wrapped.replacementText)
        XCTAssertEqual(wrappedText, "hello **world**")
        let unwrapped = StickyMarkdown.toggleInlineMarker("**", in: wrappedText, selection: wrapped.selectedRange)
        XCTAssertEqual((wrappedText as NSString).replacingCharacters(in: unwrapped.replacementRange, with: unwrapped.replacementText), "hello world")

        let intraword = StickyMarkdown.toggleInlineMarker("*", in: "foo_bar_baz", selection: NSRange(location: 4, length: 3))
        XCTAssertEqual(("foo_bar_baz" as NSString).replacingCharacters(in: intraword.replacementRange, with: intraword.replacementText), "foo_*bar*_baz")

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

    func testHeightDragTracksPanelEdgeAndResizesCardsWhenScrolled() {
        for count in [2, 4, 6] {
            // One row, a partially filled second row, then a separate row for the add button.
            let layout = StickyStripLayout(noteCount: count, cardSize: .standard, availableWidth: 794, availableHeight: 1500)
            let resized = StickyStripLayout(noteCount: count, cardSize: .standard, customCardHeight: layout.cardHeight(afterDraggingBy: 42),
                                            availableWidth: 794, availableHeight: 1500)
            XCTAssertEqual(resized.plateSize.height - layout.plateSize.height, 42)
        }

        let capped = StickyStripLayout(noteCount: 6, cardSize: .standard, availableWidth: 794, availableHeight: 580)
        XCTAssertEqual(capped.cardHeight(afterDraggingBy: 21), capped.cardBodyHeight + 21)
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

    func testStripLayoutWrappingClampingAndInfiniteBounds() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800), visible = CGRect(x: 0, y: 36, width: 1000, height: 764), anchor = CGRect(x: 10, y: 0, width: 32, height: 32)
        let grid = StickyStripLayout.plateFrame(noteCount: 6, cardSize: .standard, anchor: anchor, screenFrame: screen, visibleFrame: visible)
        XCTAssertEqual(grid.layout.columns, 3); XCTAssertEqual(grid.layout.rowCount, 2)
        XCTAssertFalse(grid.layout.addButtonOnNewRow); XCTAssertTrue(grid.layout.needsVerticalScroll)

        let wrappedAdd = StickyStripLayout.plateFrame(noteCount: 6, cardSize: .standard, anchor: anchor, screenFrame: CGRect(x: 0, y: 0, width: 810, height: 800), visibleFrame: visible)
        XCTAssertEqual(wrappedAdd.layout.rowCount, 3); XCTAssertTrue(wrappedAdd.layout.addButtonOnNewRow)

        let custom = StickyStripLayout.plateFrame(noteCount: 2, cardSize: .standard, customCardHeight: 900, anchor: anchor, screenFrame: screen, visibleFrame: CGRect(x: 0, y: 36, width: 1000, height: 900))
        XCTAssertEqual(custom.layout.cardBodyHeight, StickyStripLayout.cardHeightRange.upperBound)
        XCTAssertLessThan(StickyStripLayout.plateFrame(noteCount: 1, cardSize: .large, anchor: anchor, screenFrame: screen, visibleFrame: CGRect(x: 0, y: 36, width: 1000, height: 260)).layout.cardBodyHeight, StickyCardSize.large.cardHeight)
        XCTAssertEqual(StickyStripLayout(noteCount: 4, cardSize: .standard, availableWidth: .infinity, availableHeight: .infinity).columns, 4)
    }
}
