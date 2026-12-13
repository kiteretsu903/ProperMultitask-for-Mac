import Foundation
import CoreGraphics
import XCTest
@testable import TaskbarCore

final class StickyNotesTests: XCTestCase {
    func testDocumentRoundTripValidationAndImportModes() throws {
        let id1 = UUID()
        let id2 = UUID()
        let id3 = UUID()
        let baseDate = Date(timeIntervalSince1970: 1_700_000_000)

        let doc = StickyNotesDocument(notes: [
            StickyNote(id: id1, content: "# First\nBody", color: .yellow, createdAt: baseDate, updatedAt: baseDate),
            StickyNote(id: id2, content: "Second", color: .cyan, createdAt: baseDate, updatedAt: baseDate),
        ])

        let encoded = try doc.encode()
        let decoded = try StickyNotesDocument.decode(encoded)
        XCTAssertEqual(decoded, doc)

        let badVersion = Data(#"{"version":99,"notes":[]}"#.utf8)
        XCTAssertThrowsError(try StickyNotesDocument.decode(badVersion))

        let duplicateIDs = StickyNotesDocument(notes: [
            StickyNote(id: id1, content: "A", color: .yellow),
            StickyNote(id: id1, content: "B", color: .pink),
        ])
        XCTAssertThrowsError(try duplicateIDs.validate())

        let incoming = StickyNotesDocument(notes: [
            StickyNote(id: id2, content: "Overwritten?", color: .purple),
            StickyNote(id: id3, content: "Third", color: .green),
        ])

        let merged = doc.importing(incoming, mode: .merge)
        XCTAssertEqual(merged.addedCount, 1)
        XCTAssertEqual(merged.skippedDuplicates, 1)
        XCTAssertEqual(merged.document.notes.map(\.id), [id1, id2, id3])
        XCTAssertEqual(merged.document.notes[1].content, "Second")

        let replaced = doc.importing(incoming, mode: .replace)
        XCTAssertEqual(replaced.addedCount, 2)
        XCTAssertEqual(replaced.skippedDuplicates, 0)
        XCTAssertEqual(replaced.document.notes.map(\.id), [id2, id3])
    }

    func testDerivedTitleStripsMarkdownAndFallsBackWhenBlank() {
        XCTAssertEqual(StickyNote(content: "\n  # **Project Plan** [link](https://example.com)\nmore").derivedTitle, "Project Plan link")
        XCTAssertEqual(StickyNote(content: "- [x] Ship stickies").derivedTitle, "Ship stickies")
        XCTAssertEqual(StickyNote(content: "12. Ordered item").derivedTitle, "Ordered item")
        XCTAssertEqual(StickyNote(content: "   \n\t  ").derivedTitle, "New Sticky")
        XCTAssertTrue(StickyNote(content: " \n ").isEmpty)
        XCTAssertFalse(StickyNote(content: "hi").isEmpty)
    }

    func testMarkdownParsingAndUtf16RangesWithCJKAndEmoji() {
        let text = "# 标题 🚀\n**粗体** *斜体* ~~删除~~ `code`\n- [ ] 待办 [官网](https://example.com) https://swift.org"
        let runs = StickyMarkdown.parse(text)
        let ns = text as NSString

        XCTAssertTrue(runs.contains { if case .heading(1) = $0.kind { return true }; return false })
        XCTAssertTrue(runs.contains { $0.kind == .bold && ns.substring(with: $0.range) == "粗体" })
        XCTAssertTrue(runs.contains { $0.kind == .italic && ns.substring(with: $0.range) == "斜体" })
        XCTAssertTrue(runs.contains { $0.kind == .strikethrough && ns.substring(with: $0.range) == "删除" })
        XCTAssertTrue(runs.contains { $0.kind == .inlineCode && ns.substring(with: $0.range) == "code" })
        XCTAssertTrue(runs.contains {
            if case let .checkbox(checked, boxRange) = $0.kind {
                return !checked && ns.substring(with: boxRange) == "[ ]"
            }
            return false
        })
        XCTAssertTrue(runs.contains {
            if case let .link(url) = $0.kind { return url.absoluteString == "https://example.com" && ns.substring(with: $0.range) == "官网" }
            return false
        })
        XCTAssertTrue(runs.contains {
            if case let .link(url) = $0.kind { return url.absoluteString == "https://swift.org" }
            return false
        })

        let wrappedURLText = "**https://example.com/docs** and **see https://example.com/other**"
        let wrappedURLRuns = StickyMarkdown.parse(wrappedURLText)
        let wrappedNS = wrappedURLText as NSString
        XCTAssertTrue(wrappedURLRuns.contains {
            if case let .link(url) = $0.kind {
                return url.absoluteString == "https://example.com/docs" && wrappedNS.substring(with: $0.range) == "https://example.com/docs"
            }
            return false
        })
        XCTAssertTrue(wrappedURLRuns.contains {
            $0.kind == .bold && wrappedNS.substring(with: $0.range) == "https://example.com/docs"
        })
        XCTAssertTrue(wrappedURLRuns.contains {
            if case let .link(url) = $0.kind { return url.absoluteString == "https://example.com/other" }
            return false
        })
    }

    func testMarkdownInlineToggleCheckboxToggleAndNewlineContinuation() {
        let wrapped = StickyMarkdown.toggleInlineMarker("**", in: "hello world", selection: NSRange(location: 6, length: 5))
        let wrappedText = ( "hello world" as NSString ).replacingCharacters(in: wrapped.replacementRange, with: wrapped.replacementText)
        XCTAssertEqual(wrappedText, "hello **world**")
        XCTAssertEqual(wrapped.selectedRange, NSRange(location: 8, length: 5))

        let unwrapped = StickyMarkdown.toggleInlineMarker("**", in: wrappedText, selection: wrapped.selectedRange)
        let unwrappedText = (wrappedText as NSString).replacingCharacters(in: unwrapped.replacementRange, with: unwrapped.replacementText)
        XCTAssertEqual(unwrappedText, "hello world")
        XCTAssertEqual(unwrapped.selectedRange, NSRange(location: 6, length: 5))

        let checkboxText = "- [ ] buy milk"
        let checkedEdit = StickyMarkdown.toggleCheckbox(atUTF16Index: 3, in: checkboxText)
        XCTAssertNotNil(checkedEdit)
        let toggled = (checkboxText as NSString).replacingCharacters(in: checkedEdit!.replacementRange, with: checkedEdit!.replacementText)
        XCTAssertEqual(toggled, "- [x] buy milk")

        let cont = StickyMarkdown.handleNewline(in: "1. first", selection: NSRange(location: 8, length: 0))
        XCTAssertEqual(cont?.replacementText, "\n2. ")

        let exitEmpty = StickyMarkdown.handleNewline(in: "- [ ] ", selection: NSRange(location: 6, length: 0))
        XCTAssertEqual(exitEmpty?.replacementText, "")
        XCTAssertEqual(exitEmpty?.replacementRange, NSRange(location: 0, length: 6))

        let overflow = StickyMarkdown.handleNewline(in: "\(Int.max). item", selection: NSRange(location: "\(Int.max). item".utf16.count, length: 0))
        XCTAssertNil(overflow)
    }

    func testStripLayoutClampsToScreenAndDetectsScroll() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let visible = CGRect(x: 0, y: 36, width: 1000, height: 764)
        let anchor = CGRect(x: 10, y: 0, width: 32, height: 32)

        let empty = StickyStripLayout.plateFrame(noteCount: 0, cardSize: .standard, anchor: anchor, screenFrame: screen, visibleFrame: visible)
        XCTAssertGreaterThanOrEqual(empty.frame.minX, screen.minX + StickyStripLayout.screenMargin)
        XCTAssertFalse(empty.layout.needsHorizontalScroll)

        let crowded = StickyStripLayout.plateFrame(noteCount: 6, cardSize: .standard, anchor: anchor, screenFrame: screen, visibleFrame: visible)
        XCTAssertLessThanOrEqual(crowded.frame.maxX, screen.maxX - StickyStripLayout.screenMargin)
        XCTAssertTrue(crowded.layout.needsHorizontalScroll)

        let shortVisible = CGRect(x: 0, y: 36, width: 1000, height: 260)
        let clamped = StickyStripLayout.plateFrame(noteCount: 1, cardSize: .large, anchor: anchor, screenFrame: screen, visibleFrame: shortVisible)
        XCTAssertLessThan(clamped.layout.cardBodyHeight, StickyCardSize.large.cardHeight)
    }
}
