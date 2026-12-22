import Testing
@testable import TableGlassKit

@Suite("Core information")
@MainActor
struct CoreInfoModelTests {
    private struct Unreachable: Error {}

    @Test("It lists the engines of the real core")
    func listsEngines() {
        let names = CoreInfoModel().engines.map(\.name)
        #expect(names == ["PostgreSQL", "MySQL", "MariaDB", "SQLite", "Redis", "Valkey", "MongoDB"])
    }

    @Test("It shows a placeholder until the SQLite version arrives")
    func startsLoading() {
        #expect(CoreInfoModel().sqliteVersion == .loading)
        #expect(CoreInfoModel().sqliteVersion.text == "…")
    }

    @Test("It gets the SQLite version from the real core")
    func loadsFromCore() async {
        let model = CoreInfoModel()
        await model.load()
        guard case .loaded(let version) = model.sqliteVersion else {
            Issue.record("expected a version, got \(model.sqliteVersion)")
            return
        }
        #expect(version.split(separator: ".").count >= 3)
    }

    @Test("A failure is shown, not hidden")
    func showsFailure() async {
        let model = CoreInfoModel(loadSQLiteVersion: { throw Unreachable() })
        await model.load()
        guard case .failed = model.sqliteVersion else {
            Issue.record("expected a failure, got \(model.sqliteVersion)")
            return
        }
        #expect(model.sqliteVersion.text.hasPrefix("unavailable"))
    }
}
