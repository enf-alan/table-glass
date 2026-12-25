import Foundation
import TableGlassCore

/// "Connection > View Using Encoding": a connection whose text can be read in another encoding.
public protocol EncodingViewing: Sendable {
    /// A name of the server ("latin1", "WIN1251"); `nil` is the normal way, where the server converts.
    func viewUsing(encoding: String?) async throws
}

extension WorkspaceModel {
    var viewsEncodings: Bool { link == .connected && backend is EncodingViewing && connection.driver != .sqlite }

    /// Reads text in the chosen encoding from now on, and reads the tabs again. Tabs with changes stay as they are.
    func view(using encoding: String?) async {
        guard encoding != viewEncoding, let viewer = backend as? EncodingViewing else { return }
        do {
            try await viewer.viewUsing(encoding: encoding)
            viewEncoding = encoding
            for tab in tabs where !tab.hasPendingChanges { await grids[tab.id]?.reload() }
        } catch {
            lastProblem = "The encoding could not be changed: \(error.localizedDescription)"
        }
    }

    /// After a reconnect the server starts with its own encoding again.
    func restoreEncoding(on opened: WorkspaceBackend) async {
        guard let encoding = viewEncoding else { return }
        do { try await (opened as? EncodingViewing)?.viewUsing(encoding: encoding) } catch { viewEncoding = nil }
    }
}

extension EncodingList {
    /// "WIN1251 - Cyrillic" stands for WIN1251; the first one of a list is the normal way.
    static func name(of title: String, for driver: Driver?) -> String? {
        guard title != groups(for: driver).first?.first else { return nil }
        return title.components(separatedBy: " - ").first
    }

    static func isReadable(_ title: String, for driver: Driver?) -> Bool {
        name(of: title, for: driver).map(canReadEncoding(name:)) ?? true
    }
}
