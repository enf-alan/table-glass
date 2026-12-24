import AppKit
import Foundation
import Testing
@testable import TableGlassKit

@Suite("SQL editor: several carets")
@MainActor
struct EditorCaretTests {
    private func editor(_ text: String) -> EditorTextView {
        let view = EditorTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 200))
        view.string = text
        return view
    }

    @Test("Typing, Return and deleting go to every caret; moving the selection ends it")
    func typing() {
        let view = editor("a\nb\nc")
        view.setCarets([Caret(1), Caret(3), Caret(5)])
        view.insertText("xy", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(view.string == "axy\nbxy\ncxy")
        view.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        #expect(view.string == "ax\nbx\ncx")
        view.doCommand(by: #selector(NSResponder.moveToBeginningOfLine(_:)))
        view.insertText("-", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(view.string == "-ax\n-bx\n-cx")
        view.doCommand(by: #selector(NSResponder.deleteForward(_:)))
        #expect(view.string == "-x\n-x\n-x")
        view.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(view.carets.isEmpty)
    }

    @Test("⌘D selects the word, then each next place of the whole word, and from the top again")
    func nextOccurrence() {
        let view = editor("id = my_id or id = ID and id")
        view.setSelectedRange(NSRange(location: 15, length: 0))
        view.duplicateRows(nil)
        #expect(view.selectedRange() == NSRange(location: 14, length: 2))
        view.duplicateRows(nil)
        #expect(view.carets.map(\.range.location) == [14, 26])
        view.duplicateRows(nil)
        #expect(view.carets.map(\.range.location) == [0, 14, 26])
        view.duplicateRows(nil)
        #expect(view.carets.count == 3)
        view.insertText("k", replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(view.string == "k = my_id or k = ID and k")
    }

    @Test("A block marks the same columns; short lines are left out; a caret can be added on the next line")
    func block() {
        let text = "abcd\nx\nefgh" as NSString
        #expect(EditorCarets.block(from: 2, to: 11, in: text).map(\.range) == [NSRange(location: 2, length: 2), NSRange(location: 9, length: 2)])
        #expect(EditorCarets.addingLine([Caret(0)], up: false, in: text).map(\.head) == [0, 5])
        #expect(EditorCarets.addingLine([Caret(0)], up: true, in: text).map(\.head) == [0])
    }

    @Test("Each caret gets its own line of the clipboard only when there are as many")
    func merging() {
        #expect(EditorCarets.merged([Caret(4), Caret(4), Caret(NSRange(location: 1, length: 3))]).count == 1)
        #expect(EditorCarets.moved([Caret(1), Caret(3)], .left, extending: true, in: "abcd").map(\.range) == [NSRange(location: 0, length: 1), NSRange(location: 2, length: 1)])
    }
}

@Suite("SQL editor: folding")
struct EditorFoldingTests {
    @Test("Brackets, statements and comments over several lines can be folded, one region per line")
    func regions() {
        let sql = "select (\n 1\n);\n/* a\nb */\nselect 1;"
        let found = EditorFolding.regions(in: sql, sql: true, backslashEscapes: false)
        #expect(found.map(\.line) == [0, 15])
        #expect(found[0].hidden == NSRange(location: 8, length: 5))
        #expect(EditorFolding.regions(in: "select '(\n)' from t where a = 1", sql: false, backslashEscapes: false).isEmpty)
    }

    @Test("What stands behind a fold goes on on the same line")
    @MainActor
    func layout() throws {
        let view = EditorTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        view.string = "a (\n b\n c\n) d\ne"
        let layout = try #require(view.layoutManager)
        layout.delegate = view
        func line(_ index: Int) -> CGFloat { layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: index), effectiveRange: nil).minY }
        func x(_ index: Int) -> CGFloat { layout.location(forGlyphAt: layout.glyphIndexForCharacter(at: index)).x }
        #expect(line(10) > line(0))
        view.folded = [NSRange(location: 3, length: 7)]
        layout.invalidateGlyphs(forCharacterRange: view.folded[0], changeInLength: 0, actualCharacterRange: nil)
        layout.invalidateLayout(forCharacterRange: view.folded[0], actualCharacterRange: nil)
        layout.ensureLayout(for: try #require(view.textContainer))
        #expect(line(10) == line(0))
        #expect(x(10) > x(2))
        let height = layout.defaultLineHeight(for: view.font ?? .systemFont(ofSize: 12))
        #expect(line(14) - line(0) < height * 1.8, "\(line(14)) \(line(0)) \(height)")
    }

    @Test("Folds move with the text before them and open when they are changed")
    func shifting() {
        let fold = [NSRange(location: 10, length: 5)]
        #expect(EditorFolding.shifted(fold, edited: NSRange(location: 0, length: 3), delta: 3) == [NSRange(location: 13, length: 5)])
        #expect(EditorFolding.shifted(fold, edited: NSRange(location: 20, length: 1), delta: 1) == fold)
        #expect(EditorFolding.shifted(fold, edited: NSRange(location: 12, length: 1), delta: 1).isEmpty)
    }
}

@Suite("SQL editor: Vim keys")
struct VimKeyTests {
    /// Types the keys as the editor does; "⎋" is Esc. Returns the text and where the caret is.
    private func type(_ keys: String, _ text: String, at: Int = 0) -> (text: String, caret: Int) {
        var vim = VimKeys()
        var text = text
        var selection = NSRange(location: at, length: 0)
        for key in keys {
            let outcome = key == "⎋" ? vim.escape(text: text, selection: selection) : vim.press(String(key), text: text, selection: selection)
            if outcome.passes {
                text = (text as NSString).replacingCharacters(in: selection, with: String(key))
                selection = NSRange(location: selection.location + (String(key) as NSString).length, length: 0)
            }
            if let edit = outcome.edit {
                text = (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
                selection = edit.selection
            }
            if let wanted = outcome.selection { selection = wanted }
            #expect(selection.location >= 0 && selection.location + selection.length <= (text as NSString).length)
        }
        return (text, selection.location)
    }

    @Test("Motions", arguments: [
        ("w", 4), ("2w", 8), ("e", 2), ("$", 12), ("w0", 0), ("fb", 4), ("tb", 3), ("j", 14), ("G", 14), ("Ggg", 0), ("wb", 0), ("3l", 3), ("jk", 0), ("$b", 8),
    ])
    func motions(keys: String, place: Int) {
        #expect(type(keys, "one bwo three\nfour").caret == place)
    }

    @Test("Changes", arguments: [
        ("dw", "bwo three\nfour"), ("d2w", "three\nfour"), ("dd", "four"), ("ddp", "four\none bwo three"), ("D", "\nfour"), ("x", "ne bwo three\nfour"),
        ("cwhi⎋", "hi bwo three\nfour"), ("ihi ⎋", "hi one bwo three\nfour"), ("A!⎋", "one bwo three!\nfour"), ("onew⎋", "one bwo three\nnew\nfour"),
        ("Onew⎋", "new\none bwo three\nfour"), ("yyP", "one bwo three\none bwo three\nfour"), ("ywP", "one one bwo three\nfour"), ("J", "one bwo three four"),
        ("rX", "Xne bwo three\nfour"), ("~", "One bwo three\nfour"), ("dG", ""), ("jdd", "one bwo three"), ("wdiw", "one  three\nfour"), ("wdaw", "one three\nfour"),
        ("dfb", "wo three\nfour"), ("dtb", "bwo three\nfour"), (">>", "  one bwo three\nfour"), ("vex", " bwo three\nfour"), ("Vd", "four"), ("gUw", "ONE bwo three\nfour"),
        ("dwdw", "three\nfour"), ("dw.", "three\nfour"), ("cwhi⎋w.", "hi hi three\nfour"), ("2x", "e bwo three\nfour"), ("viwU", "ONE bwo three\nfour"), ("zz", "one bwo three\nfour"),
        ("$dw", "one bwo thre\nfour"), ("ccnew⎋", "new\nfour"),
    ])
    func changes(keys: String, result: String) {
        #expect(type(keys, "one bwo three\nfour").text == result)
    }

    @Test("Text in brackets and quotes")
    func objects() {
        #expect(type("ci'x⎋", "a = 'one two' and", at: 7).text == "a = 'x' and")
        #expect(type("di(", "f(a, g(b), c)", at: 3).text == "f()")
        #expect(type("da(", "f(a, g(b), c)", at: 7).text == "f(a, g, c)")
        #expect(type("%x", "f(a, g(b), c)", at: 1).text == "f(a, g(b), c")
    }

    @Test("An empty text and the ends of a text are safe")
    func edges() {
        for keys in ["x", "dd", "dw", "p", "j", "k", "G", "gg", "$", "J", "vd", "Vd", "yyp", "e", "b", "%", "diw", "di(", "D", "~", "rx", ".", "}", "{", "cw⎋", "u", "o⎋", "daw", ";"] {
            _ = type(keys, "")
            _ = type(keys, "a", at: 1)
            _ = type(keys, "ab\n", at: 3)
        }
    }

    @Test("Each mode has its name; insert mode leaves the keys to the editor")
    func modes() {
        var vim = VimKeys()
        #expect(vim.mode == .normal)
        _ = vim.press("i", text: "a", selection: NSRange(location: 0, length: 0))
        #expect(vim.mode == .insert)
        #expect(vim.press("x", text: "a", selection: NSRange(location: 0, length: 0)).passes)
        _ = vim.escape(text: "a", selection: NSRange(location: 0, length: 0))
        _ = vim.press("V", text: "a", selection: NSRange(location: 0, length: 0))
        #expect(vim.mode == .visualLine)
        #expect(VimKeys().typed.isEmpty)
    }
}

@Suite("SQL editor: indent types and MongoDB suggestions")
struct EditorLayoutTests {
    @Test("Tabular layouts line the keywords up")
    func tabular() throws {
        let sql = "select a, b from t left join u on u.id = t.id where a = 1 and b in (select 1 from v) order by a"
        #expect(try SQLFormatter.beautify(sql, layout: .tabularLeft) == """
        SELECT    a,
                  b
        FROM      t
        LEFT JOIN u ON u.id = t.id
        WHERE     a = 1
        AND       b IN (
                            SELECT    1
                            FROM      v
                  )
        ORDER BY  a
        """)
        #expect(try SQLFormatter.beautify("select a from t where b = 1", layout: .tabularRight) == """
           SELECT a
             FROM t
            WHERE b = 1
        """)
        let once = try SQLFormatter.beautify(sql, layout: .tabularRight)
        #expect(try SQLFormatter.beautify(once, layout: .tabularRight) == once)
    }

    private func suggest(_ text: String) -> [String]? {
        var catalog = CompletionCatalog(tables: ["orders", "customers", "odd name"])
        catalog.isMongo = true
        return MongoCompleter.suggestions(text: text, caret: (text as NSString).length, catalog: catalog, forced: false)?.items
    }

    @Test("Collections after db., methods after a collection, cursor methods after find()")
    func mongo() {
        #expect(suggest("db.o") == ["orders"])
        #expect(suggest("db.orders.fi") == ["find(", "findOne("])
        #expect(suggest("db.orders.find({a: 1}).so") == ["sort("])
        #expect(suggest("db.getCollection('odd name').ins") == ["insertMany(", "insertOne("])
        #expect(suggest("db.")?.first == "customers")
        #expect(suggest("d") == ["db"])
        #expect(suggest("db.orders.find({name: 'db.o") == nil)
        #expect(MongoCompleter.suggestions(text: "db.o", caret: 4, catalog: CompletionCatalog(tables: ["orders"]), forced: false) == nil)
    }
}
