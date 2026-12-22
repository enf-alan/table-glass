import Observation
import TableGlassCore

/// What the launch window shows that has to be fetched first.
@MainActor
@Observable
final class WelcomeModel {
    enum Loadable: Equatable {
        case loading
        case loaded(String)
        case failed(String)

        var text: String {
            switch self {
            case .loading: "…"
            case .loaded(let value): value
            case .failed(let reason): "unavailable (\(reason))"
            }
        }
    }

    let engines: [EngineInfo]
    let coreVersion: String
    private(set) var sqliteVersion: Loadable = .loading

    @ObservationIgnored private let loadSQLiteVersion: @Sendable () async throws -> String

    init(
        engines: [EngineInfo] = supportedEngines(),
        coreVersion: String = TableGlassCore.coreVersion(),
        loadSQLiteVersion: @escaping @Sendable () async throws -> String = { try await sqliteLibraryVersion() }
    ) {
        self.engines = engines
        self.coreVersion = coreVersion
        self.loadSQLiteVersion = loadSQLiteVersion
    }

    func load() async {
        do {
            sqliteVersion = .loaded(try await loadSQLiteVersion())
        } catch {
            sqliteVersion = .failed(error.localizedDescription)
        }
    }
}
