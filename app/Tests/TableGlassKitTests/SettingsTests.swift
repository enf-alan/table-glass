import Foundation
import Testing
@testable import TableGlassKit

@MainActor
@Suite("Preferences")
struct SettingsTests {
    private func scratchDefaults() -> UserDefaults {
        let name = "tableglass.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: testSuite(name))!
        defaults.removePersistentDomain(forName: testSuite(name))
        return defaults
    }

    @Test("Settings start with the app's defaults and are remembered")
    func remembered() {
        let defaults = scratchDefaults()
        let settings = AppSettings(defaults: defaults)
        #expect(settings.newTabOpens == .query && settings.defaultSafeMode == .silent && settings.warnsWithoutWhere)
        settings.newTabOpens = .empty
        settings.defaultSafeMode = .safe2
        settings.warnsWithoutWhere = false
        let again = AppSettings(defaults: defaults)
        #expect(again.newTabOpens == .empty && again.defaultSafeMode == .safe2 && !again.warnsWithoutWhere)
        again.restoreDefaults()
        let third = AppSettings(defaults: defaults)
        #expect(third.newTabOpens == .query && third.defaultSafeMode == .silent && third.warnsWithoutWhere)
        // A value the app does not know is taken as the default.
        defaults.set("nonsense", forKey: "security.defaultSafeMode")
        #expect(AppSettings(defaults: defaults).defaultSafeMode == .silent)
    }

    @Test("A pane shows its settings; a search shows every match, from all panes")
    func panesAndSearch() {
        let model = SettingsModel()
        #expect(model.items.first == .newTabOpens && model.items.allSatisfy { $0.pane == .general } && !model.isSearching)
        model.pane = .security
        #expect(model.items == [.passcode, .changePasscode, .passcodeTouchID, .autoLock, .safeModeTouchID, .defaultSafeMode, .warnsWithoutWhere])
        model.search = "  WHERE "
        #expect(model.isSearching && model.items == [.warnsWithoutWhere])
        model.search = "theme"
        #expect(model.items == [.appearanceMode, .lightStyle, .darkStyle, .opacity, .blur, .editorFont, .tableFont, .sidebarFont])
        model.search = "autocomplete"
        #expect(model.items == [.suggestTables, .suggestFunctions, .suggestKeywords, .spaceAfterSuggestion, .completeKey, .prefixesSchemas])
        model.search = "no such setting"
        #expect(model.items.isEmpty)
        model.search = "   "
        #expect(!model.isSearching && model.items == [.passcode, .changePasscode, .passcodeTouchID, .autoLock, .safeModeTouchID, .defaultSafeMode, .warnsWithoutWhere])
        // Every setting belongs to a pane, and every pane has at least one.
        for pane in SettingsPane.allCases {
            #expect(SettingItem.allCases.contains { $0.pane == pane })
        }
        #expect(SettingsModel.versionInfo.hasPrefix("TableGlass "))
    }

    @Test("Which statements are an UPDATE or DELETE without WHERE")
    func withoutWhere() {
        #expect(SafeGate.lacksWhere("update t set a = 1"))
        #expect(SafeGate.lacksWhere("DELETE FROM t"))
        #expect(SafeGate.lacksWhere("  -- all of them\n delete from t;"))
        #expect(SafeGate.lacksWhere("update t set note = 'where is it'"))
        #expect(SafeGate.lacksWhere("update t set note = 'it''s where' /* where */ -- where"))
        #expect(SafeGate.lacksWhere("update `where` set a = 1"))
        #expect(SafeGate.lacksWhere("update t set a = \"where\""))
        #expect(SafeGate.lacksWhere("update t set nowhere = 1"))
        #expect(!SafeGate.lacksWhere("update t set a = 1 where id = 2"))
        #expect(!SafeGate.lacksWhere("DELETE FROM t\nWHERE id IN (1, 2)"))
        #expect(!SafeGate.lacksWhere("update t set note = 'x' WHERE(id = 1)"))
        #expect(!SafeGate.lacksWhere("select * from t"))
        #expect(!SafeGate.lacksWhere("insert into t values (1)"))
        #expect(!SafeGate.lacksWhere("truncate t"))
        #expect(!SafeGate.lacksWhere("updates"))
        #expect(!SafeGate.lacksWhere(""))
    }

    private func workspace(_ mode: SafeMode, warns: Bool?) -> WorkspaceModel {
        var connection = SavedConnection(driver: .postgres)
        connection.safeMode = mode
        let model = WorkspaceModel(connection: connection, connector: nil)
        if let warns {
            let settings = AppSettings(defaults: scratchDefaults())
            settings.warnsWithoutWhere = warns
            model.settings = settings
        }
        return model
    }

    private func asked(_ model: WorkspaceModel, _ statements: [String], send: Bool) async -> (SafePrompt?, Bool) {
        let task = Task { await model.confirmSending(statements) }
        for _ in 0..<50 where model.safePrompt == nil { await Task.yield() }
        let prompt = model.safePrompt
        if prompt != nil { model.answerSafePrompt(send: send) }
        return (prompt, await task.value)
    }

    @Test("Silent Mode asks only for the statements without WHERE, and only with the setting on")
    func warning() async {
        let batch = ["select 1", "delete from t", "update t set a = 1 where id = 1"]
        let (prompt, sent) = await asked(workspace(.silent, warns: true), batch, send: false)
        #expect(prompt?.statements == ["delete from t"] && prompt?.onlyWarns == true && prompt?.withoutWhere == 1 && prompt?.needsPassword == false)
        #expect(!sent)
        #expect(await asked(workspace(.silent, warns: true), batch, send: true).1)
        // Nothing risky, the setting off, or no settings at all: nothing is asked.
        #expect(await asked(workspace(.silent, warns: true), ["update t set a = 1 where id = 1"], send: false) == (nil, true))
        #expect(await asked(workspace(.silent, warns: false), batch, send: false) == (nil, true))
        #expect(await asked(workspace(.silent, warns: nil), batch, send: false) == (nil, true))
    }

    @Test("A level that asks anyway shows everything and counts the statements without WHERE")
    func warningInAlertMode() async {
        let batch = ["delete from t", "update t set a = 1", "select 1"]
        let (prompt, _) = await asked(workspace(.alert1, warns: true), batch, send: false)
        #expect(prompt?.statements == batch && prompt?.withoutWhere == 2 && prompt?.onlyWarns == false)
        let (quiet, _) = await asked(workspace(.alert1, warns: false), batch, send: false)
        #expect(quiet?.withoutWhere == 0)
    }
}
