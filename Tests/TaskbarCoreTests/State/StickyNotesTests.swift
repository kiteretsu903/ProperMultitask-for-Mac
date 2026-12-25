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
            StickyNote(id: id1, content: "# First\nBody", color: .yellow, fontSize: 15, createdAt: baseDate, updatedAt: baseDate),
            StickyNote(id: id2, content: "Second", color: .cyan, createdAt: baseDate, updatedAt: baseDate),
        ])

        let encoded = try doc.encode()
        let decoded = try StickyNotesDocument.decode(encoded)
        XCTAssertEqual(decoded, doc)
        XCTAssertEqual(decoded.notes[0].resolvedFontSize(defaultSize: 13), 15)
        XCTAssertEqual(decoded.notes[1].resolvedFontSize(defaultSize: 13), 13)

        let badFontSize = StickyNotesDocument(notes: [StickyNote(content: "Bad", fontSize: 4)])
        XCTAssertThrowsError(try badFontSize.validate())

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
        XCTAssertEqual(StickyNote(content: "\n  # **Project Plan** _draft_ [link](https://example.com)\nmore").derivedTitle, "Project Plan draft link")
        XCTAssertEqual(StickyNote(content: "- [x] Ship stickies").derivedTitle, "Ship stickies")
        XCTAssertEqual(StickyNote(content: "12. Ordered item").derivedTitle, "Ordered item")
        XCTAssertEqual(StickyNote(content: "   \n\t  ").derivedTitle, L10n.tr("New Sticky"))
        XCTAssertTrue(StickyNote(content: " \n ").isEmpty)
        XCTAssertFalse(StickyNote(content: "hi").isEmpty)
    }

    func testMarkdownParsingAndUtf16RangesWithCJKAndEmoji() {
        let text = "# 标题 🚀\n**粗体** *斜体* _下划线斜体_ foo_bar_baz F*** ~~删除~~ `code`\n> 引用\n>\n- [ ] 待办 [官网](https://example.com) https://swift.org"
        let runs = StickyMarkdown.parse(text)
        let ns = text as NSString

        XCTAssertTrue(runs.contains { if case .heading(1) = $0.kind { return true }; return false })
        XCTAssertTrue(runs.contains { $0.kind == .bold && ns.substring(with: $0.range) == "粗体" })
        XCTAssertTrue(runs.contains { $0.kind == .italic && ns.substring(with: $0.range) == "斜体" })
        XCTAssertTrue(runs.contains { $0.kind == .italic && ns.substring(with: $0.range) == "下划线斜体" })
        XCTAssertFalse(runs.contains { $0.kind == .italic && ns.substring(with: $0.range) == "bar" })
        XCTAssertFalse(runs.contains { ($0.kind == .bold || $0.kind == .italic) && ns.substring(with: $0.range).contains("F") })
        XCTAssertEqual(runs.filter { $0.kind == .blockquote }.count, 2)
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

        let twoLine = "**bold**\n_italic_"
        let twoLineRuns = StickyMarkdown.parse(twoLine)
        let twoLineNS = twoLine as NSString
        XCTAssertTrue(twoLineRuns.contains { $0.kind == .italic && twoLineNS.substring(with: $0.range) == "italic" })
        XCTAssertEqual(twoLineRuns.filter { $0.kind == .syntaxMarker }.count, 4)

        let snakeURLText = "file_name https://example.com/path_"
        let snakeURLRuns = StickyMarkdown.parse(snakeURLText)
        XCTAssertTrue(snakeURLRuns.contains {
            if case let .link(url) = $0.kind { return url.absoluteString == "https://example.com/path_" }
            return false
        })

        let listRuns = StickyMarkdown.parse("- Bullet\n1. First")
        XCTAssertEqual(listRuns.filter { $0.kind == .listMarker }.count, 2)
        XCTAssertEqual(listRuns.filter { $0.kind == .syntaxMarker }.count, 0)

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

        let underscoreUnwrap = StickyMarkdown.toggleInlineMarker("*", in: "_note_", selection: NSRange(location: 1, length: 4))
        let underscoreUnwrapped = ("_note_" as NSString).replacingCharacters(in: underscoreUnwrap.replacementRange, with: underscoreUnwrap.replacementText)
        XCTAssertEqual(underscoreUnwrapped, "note")

        let intrawordItalic = StickyMarkdown.toggleInlineMarker("*", in: "foo_bar_baz", selection: NSRange(location: 4, length: 3))
        let intrawordResult = ("foo_bar_baz" as NSString).replacingCharacters(in: intrawordItalic.replacementRange, with: intrawordItalic.replacementText)
        XCTAssertEqual(intrawordResult, "foo_*bar*_baz")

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

    func testStripLayoutWrapsRowsClampsHeightAndDetectsVerticalScroll() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let visible = CGRect(x: 0, y: 36, width: 1000, height: 764)
        let anchor = CGRect(x: 10, y: 0, width: 32, height: 32)

        let empty = StickyStripLayout.plateFrame(noteCount: 0, cardSize: .standard, anchor: anchor, screenFrame: screen, visibleFrame: visible)
        XCTAssertGreaterThanOrEqual(empty.frame.minX, screen.minX + StickyStripLayout.screenMargin)
        XCTAssertFalse(empty.layout.needsVerticalScroll)

        // 1000pt width fits 3 standard cards + trailing '+' on row 2 (820pt <= 960pt).
        let grid = StickyStripLayout.plateFrame(noteCount: 6, cardSize: .standard, anchor: anchor, screenFrame: screen, visibleFrame: visible)
        XCTAssertLessThanOrEqual(grid.frame.maxX, screen.maxX - StickyStripLayout.screenMargin)
        XCTAssertEqual(grid.layout.columns, 3)
        XCTAssertEqual(grid.layout.rowCount, 2)
        XCTAssertFalse(grid.layout.addButtonOnNewRow)
        XCTAssertTrue(grid.layout.needsVerticalScroll)

        // 810pt width fits 3 standard cards (764pt) but forces '+' onto a 3rd row.
        let narrowScreen = CGRect(x: 0, y: 0, width: 810, height: 800)
        let wrappedAdd = StickyStripLayout.plateFrame(noteCount: 6, cardSize: .standard, anchor: anchor, screenFrame: narrowScreen, visibleFrame: visible)
        XCTAssertEqual(wrappedAdd.layout.columns, 3)
        XCTAssertEqual(wrappedAdd.layout.rowCount, 3)
        XCTAssertTrue(wrappedAdd.layout.addButtonOnNewRow)

        let tallVisible = CGRect(x: 0, y: 36, width: 1000, height: 900)
        let custom = StickyStripLayout.plateFrame(noteCount: 2, cardSize: .standard, customCardHeight: 900, anchor: anchor, screenFrame: screen, visibleFrame: tallVisible)
        XCTAssertEqual(custom.layout.cardBodyHeight, StickyStripLayout.cardHeightRange.upperBound)

        let shortVisible = CGRect(x: 0, y: 36, width: 1000, height: 260)
        let clamped = StickyStripLayout.plateFrame(noteCount: 1, cardSize: .large, anchor: anchor, screenFrame: screen, visibleFrame: shortVisible)
        XCTAssertLessThan(clamped.layout.cardBodyHeight, StickyCardSize.large.cardHeight)

        let infiniteLayout = StickyStripLayout(noteCount: 4, cardSize: .standard, availableWidth: .infinity, availableHeight: .infinity)
        XCTAssertEqual(infiniteLayout.columns, 4)
    }

    func testTodoProgressSearchMatchingAndFloatingFrameValidation() throws {
        XCTAssertNil(StickyNote(content: "Plain note\n- bullet").todoProgress)
        XCTAssertNil(StickyNote(content: "Intro\u{000C}- [x] Done").todoProgress)

        let partial = StickyNote(content: "# Sprint\n- [ ] Task A\n- [X] Task B\n- [ ] Task C")
        XCTAssertEqual(partial.todoProgress, StickyTodoProgress(completed: 1, total: 3))
        XCTAssertEqual(partial.todoProgress?.isComplete, false)
        XCTAssertEqual(partial.todoProgress?.badgeText, "1/3")

        let done = StickyNote(content: "- [x] One\n- [x] Two")
        XCTAssertEqual(done.todoProgress, StickyTodoProgress(completed: 2, total: 2))
        XCTAssertEqual(done.todoProgress?.isComplete, true)

        let note = StickyNote(content: "# **Launch Checklist**\nCall Alice about budget")
        XCTAssertTrue(note.matchesSearch("  "))
        XCTAssertTrue(note.matchesSearch("launch checklist"))
        XCTAssertTrue(note.matchesSearch("ALICE"))
        XCTAssertFalse(note.matchesSearch("groceries"))

        let validFrame = StickyWindowFrame(x: 120, y: 200, width: 280, height: 320)
        let docWithFloat = StickyNotesDocument(notes: [StickyNote(content: "Pinned", floatingFrame: validFrame)])
        let roundTrip = try StickyNotesDocument.decode(try docWithFloat.encode())
        XCTAssertEqual(roundTrip.notes[0].floatingFrame, validFrame)

        let badFrame = StickyNotesDocument(notes: [StickyNote(content: "Too small", floatingFrame: StickyWindowFrame(x: 0, y: 0, width: 80, height: 300))])
        XCTAssertThrowsError(try badFrame.validate())

        let nanFrame = StickyNotesDocument(notes: [StickyNote(content: "NaN", floatingFrame: StickyWindowFrame(x: .nan, y: 0, width: 260, height: 300))])
        XCTAssertThrowsError(try nanFrame.validate())

        // Importing external stickies strips any floatingFrame so foreign coordinates do not pop open windows.
        let imported = StickyNotesDocument().importing(docWithFloat, mode: .replace)
        XCTAssertEqual(imported.document.notes.count, 1)
        XCTAssertNil(imported.document.notes[0].floatingFrame)
    }

    func testRangeScopedMarkdownParseMatchesFullDocumentForTargetLines() {
        let doc = "# Header\n**bold** *ital* `code`\n- [ ] task https://example.com\n> quote _under_\n1. **ordered**"
        let ns = doc as NSString
        let full = StickyMarkdown.parse(doc)
        var offset = 0
        while offset < ns.length {
            var start = 0, end = 0, contentsEnd = 0
            ns.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: offset, length: 0))
            let lineRange = NSRange(location: start, length: contentsEnd - start)
            let probe = NSRange(location: min(start + max(0, lineRange.length / 2), ns.length), length: 0)
            let scoped = StickyMarkdown.parse(doc, in: probe)
            let expected = full.filter { run in
                let r = run.range
                return r.location >= start && NSMaxRange(r) <= contentsEnd
            }
            XCTAssertEqual(scoped, expected)
            offset = max(end, offset + 1)
        }
    }
}
