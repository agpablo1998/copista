import AppKit
import Testing

@testable import trug

// Fast checks of the pure logic, plus two end-to-end reads of text drawn in memory.
// Recognition quality is measured separately: see Tests/accuracy/validate.py.

@Suite struct MarkdownTables {
    @Test func padsColumnsAndRightAlignsNumbers() {
        let table = markdownTable([["Name", "Qty"], ["Apple", "3"], ["Pear", "12"]])
        #expect(
            table == """
                | Name  | Qty |
                | ----- | --: |
                | Apple |   3 |
                | Pear  |  12 |
                """)
    }

    @Test func fillsShortRows() {
        let table = markdownTable([["A", "B", "C"], ["1"]])
        #expect(table.split(separator: "\n").allSatisfy { $0.filter { $0 == "|" }.count == 4 })
    }

    @Test func emptyGridGivesNothing() {
        #expect(markdownTable([]) == "")
    }
}

@Suite struct Numbers {
    @Test(arguments: [
        ("- 19.7%", "-19.7%"), ("3, 105", "3,105"), ("12 %", "12%"), ("$ 1,284.50", "$1,284.50"),
    ])
    func removesStraySpacesInsideNumbers(_ input: String, _ expected: String) {
        #expect(tidyNumber(input) == expected)
    }

    @Test func leavesWordsAlone() {
        #expect(tidyNumber("Tornillo 8 mm, largo") == "Tornillo 8 mm, largo")
        #expect(!looksNumeric("Hotel booking"))
        #expect(looksNumeric("(1,250.00)"))
    }
}

@Suite struct Voting {
    @Test func majorityWins() {
        #expect(voteIndex(["cat", "cot", "cot"]) == 1)
    }

    @Test func somethingBeatsNothing() {
        #expect(voteIndex(["", "North", ""]) == 1)
    }

    @Test func cleanLatinBeatsLookalikeLetters() {
        // "Нello" starts with a Cyrillic letter that looks like H.
        #expect(voteIndex(["Нello", "Hello", "Нello"], latinDominant: true) == 1)
    }
}

@Suite struct Shortcuts {
    @Test func parsesModifiersInAnyOrder() {
        #expect(Hotkey("cmd+shift+4")?.display == "⇧⌘4")
        #expect(Hotkey("shift+cmd+4")?.display == "⇧⌘4")
        #expect(Hotkey("ctrl+alt+cmd+f5")?.display == "⌃⌥⌘F5")
    }

    @Test func rejectsShortcutsWithoutAKey() {
        #expect(Hotkey("cmd+shift") == nil)
        #expect(Hotkey("") == nil)
        #expect(Hotkey("cmd+notakey") == nil)
    }

    @Test func defaultsAreDistinctAndValid() {
        // An empty default means "menu only".
        let defaults = Action.allCases.map(\.defaultHotkey).filter { !$0.isEmpty }
        #expect(Set(defaults).count == defaults.count)
        #expect(defaults.allSatisfy { Hotkey($0) != nil })
    }

    @Test func defaultsAreTheFamiliarScreenshotKeys() {
        #expect(Action.regionToClipboardAndFile.defaultHotkey == "cmd+shift+2")
        #expect(Action.screenToClipboardAndFile.defaultHotkey == "cmd+shift+3")
        #expect(Action.regionToClipboard.defaultHotkey == "cmd+shift+4")
        #expect(Action.ocr.defaultHotkey == "cmd+shift+5")
    }

    @Test func builtInShortcutsOnTheSameKeysCountAsClashes() {
        // With nothing in the preferences, the built-ins are on with their standard keys.
        setenv("TRUG_SYMBOLICHOTKEYS_DOMAIN", "io.github.agpablo1998.trug.tests-\(UUID().uuidString)", 1)
        defer { unsetenv("TRUG_SYMBOLICHOTKEYS_DOMAIN") }
        let defaults = Action.allCases.compactMap { Hotkey($0.defaultHotkey) }
        #expect(Set(SystemShortcuts.clashes(with: defaults).map(\.id)) == [28, 30, 184])
        #expect(SystemShortcuts.clashes(with: [Hotkey("cmd+shift+1")!]).isEmpty)
    }

    @Test func versionIsSemantic() {
        #expect(trugVersion.range(of: #"^\d+\.\d+\.\d+$"#, options: .regularExpression) != nil)
    }
}

/// Draws lines of text on a white canvas, the way a screenshot of an app would look.
private func image(of lines: [String], fontSize: CGFloat = 30) -> CGImage? {
    let font = NSFont.systemFont(ofSize: fontSize)
    let size = CGSize(width: 900, height: CGFloat(lines.count) * fontSize * 2 + 60)
    let picture = NSImage(size: size, flipped: true) { rect in
        NSColor.white.setFill()
        rect.fill()
        for (i, line) in lines.enumerated() {
            (line as NSString).draw(
                at: NSPoint(x: 40, y: 30 + CGFloat(i) * fontSize * 2),
                withAttributes: [.font: font, .foregroundColor: NSColor.black])
        }
        return true
    }
    return picture.cgImage(forProposedRect: nil, context: nil, hints: nil)
}

@Suite struct Recognition {
    @Test func readsPlainText() async throws {
        let picture = try #require(image(of: ["Invoice 2048 is due on Friday", "Total: 1,250.00"]))
        let out = try await recognizeMarkdown(image: picture)
        #expect(out.markdown.contains("Invoice 2048 is due on Friday"))
        #expect(out.markdown.contains("1,250.00"))
        #expect(out.tableShapes.isEmpty)
    }

    @Test func readsKeySymbols() async throws {
        let picture = try #require(image(of: ["Press ⌘C to copy and ⇧⌘4 to capture"]))
        let out = try await recognizeMarkdown(image: picture)
        #expect(out.markdown.contains("⌘C"))
        #expect(out.markdown.contains("⇧⌘4"))
    }
}
