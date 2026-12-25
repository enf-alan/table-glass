import Foundation
import Testing
@testable import TableGlassKit

@Suite("SQL editor: text commands")
struct SQLEditingTests {
    private func apply(_ action: EditorAction, _ text: String, _ selection: NSRange) throws -> (text: String, selection: NSRange)? {
        guard let edit = try SQLEditing.edit(action, text: text, selection: selection) else { return nil }
        return ((text as NSString).replacingCharacters(in: edit.range, with: edit.replacement), edit.selection)
    }

    @Test("Beautify takes the whole text, or only the selection")
    func beautify() throws {
        let all = try #require(try apply(.beautify, "select 1; select 2", NSRange(location: 3, length: 0)))
        #expect(all.text == "SELECT\n  1;\n\nSELECT\n  2")
        #expect(all.selection == NSRange(location: 3, length: 0))
        let part = try #require(try apply(.beautify, "select 1; select 2", NSRange(location: 10, length: 8)))
        #expect(part.text == "select 1; SELECT\n  2")
        #expect(part.selection == NSRange(location: 10, length: 10))
        // Nothing to do: no change is asked for.
        #expect(try apply(.beautify, "SELECT\n  1", NSRange(location: 0, length: 0)) == nil)
        #expect(try apply(.beautify, "  ", NSRange(location: 0, length: 0)) == nil)
        #expect(throws: SQLFormatter.Failure.self) { try apply(.beautify, "select (", NSRange(location: 0, length: 0)) }
    }

    @Test("Toggle Line Comment comments the lines of the selection, and takes the comment off again")
    func lineComment() throws {
        let text = "select 1\n  from t\n\nwhere a"
        let on = try #require(try apply(.toggleLineComment, text, NSRange(location: 3, length: 12)))
        #expect(on.text == "-- select 1\n  -- from t\n\nwhere a")
        #expect(on.selection == NSRange(location: 0, length: 23))
        let off = try #require(try apply(.toggleLineComment, on.text, on.selection))
        #expect(off.text == text)
        // With no selection: the line of the caret, and the caret keeps its place in the text.
        let one = try #require(try apply(.toggleLineComment, text, NSRange(location: 22, length: 0)))
        #expect(one.text == "select 1\n  from t\n\n-- where a")
        #expect(one.selection == NSRange(location: 25, length: 0))
        // A mix of commented and plain lines gets commented.
        let mixed = try #require(try apply(.toggleLineComment, "--a\nb", NSRange(location: 0, length: 5)))
        #expect(mixed.text == "-- --a\n-- b")
        #expect(try apply(.toggleLineComment, "\n\n", NSRange(location: 1, length: 0)) == nil)
    }

    @Test("Toggle Block Comment wraps the selection, or the line, and unwraps it again")
    func blockComment() throws {
        let on = try #require(try apply(.toggleBlockComment, "select a, b from t", NSRange(location: 7, length: 4)))
        #expect(on.text == "select /* a, b */ from t")
        #expect(on.selection == NSRange(location: 7, length: 10))
        let off = try #require(try apply(.toggleBlockComment, on.text, on.selection))
        #expect(off.text == "select a, b from t")
        let line = try #require(try apply(.toggleBlockComment, "a\n  where x\nb", NSRange(location: 5, length: 0)))
        #expect(line.text == "a\n  /* where x */\nb")
    }

    @Test("The caret position is given as line, column and offset")
    func position() {
        #expect(SQLEditing.position(in: "", selection: NSRange(location: 0, length: 0)) == "line 1, column 1, location 0")
        #expect(SQLEditing.position(in: "ab\ncd", selection: NSRange(location: 4, length: 0)) == "line 2, column 2, location 4")
        #expect(SQLEditing.position(in: "ab\ncd", selection: NSRange(location: 3, length: 2)) == "line 2, column 1, location 3 (2 selected)")
    }

    @MainActor
    @Test("Font size steps through the list and is remembered; wrap is on at first")
    func settings() throws {
        let name = "tableglass-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: testSuite(name)))
        defer { defaults.removePersistentDomain(forName: testSuite(name)) }
        let settings = EditorSettings(defaults: defaults)
        #expect(settings.fontSize == 13)
        #expect(settings.wrapLines)
        settings.increaseFontSize()
        settings.increaseFontSize()
        #expect(settings.fontSize == 15)
        settings.fontSize = 48
        settings.increaseFontSize()
        #expect(settings.fontSize == 48)
        #expect(!settings.canIncrease)
        settings.fontSize = 9
        settings.decreaseFontSize()
        #expect(settings.fontSize == 9)
        settings.wrapLines = false
        let again = EditorSettings(defaults: defaults)
        #expect(again.fontSize == 9)
        #expect(!again.wrapLines)
    }

    @MainActor
    @Test("The editor asks its text view for the change, and says when the text cannot be formatted")
    func model() async {
        let editor = QueryTabModel(runner: nil)
        editor.text = "select 1"
        editor.perform(.beautify)
        #expect(editor.editRequest?.replacement == "SELECT\n  1")
        #expect(editor.editRevision == 1)
        editor.text = "select ("
        editor.perform(.beautify)
        #expect(editor.editRevision == 1)
        #expect(editor.status == "This text cannot be formatted: a bracket is not closed.")
        #expect(editor.statusIsError)
        #expect(editor.caretText == "line 1, column 1, location 0")
        #expect(!editor.canExplain)
        await editor.run(.current, explain: true)
        #expect(editor.status == "Not connected. Press ⇧⌘R to connect again.")
    }
}
