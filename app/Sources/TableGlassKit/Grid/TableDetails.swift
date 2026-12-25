import SwiftUI

/// One thing the database knows about a table, such as its engine.
public struct TableDetail: Equatable, Sendable, Identifiable {
    /// What it is, as the core names it: "engine", "data_bytes".
    public var key: String
    public var value: String
    public var id: String { key }

    public init(key: String, value: String) {
        self.key = key
        self.value = value
    }

    private static let labels = [
        "rows": "Rows", "data_bytes": "Data size", "index_bytes": "Index size", "total_bytes": "Total size", "auto_increment": "Next auto increment",
    ]

    /// "row_format" is shown as "Row format".
    public var label: String {
        Self.labels[key] ?? key.replacingOccurrences(of: "_", with: " ").prefix(1).uppercased() + key.replacingOccurrences(of: "_", with: " ").dropFirst()
    }

    /// The value as it is shown: bytes as KB and MB, an estimated count with a "~".
    public var text: String {
        if key.hasSuffix("_bytes"), let bytes = Int64(value) { return bytes.formatted(.byteCount(style: .file)) }
        if key == "rows" || key == "auto_increment" {
            let isEstimate = value.hasPrefix("~")
            if let number = Int64(isEstimate ? String(value.dropFirst()) : value) { return (isEstimate ? "~" : "") + number.formatted(.number.locale(Locale(identifier: "en_US"))) }
        }
        return value
    }
}

/// Knows more about a table than its rows and columns.
public protocol TableDetailing: Sendable {
    func tableDetails(table: String, schema: String?) async throws -> [TableDetail]
}

/// The details of the table in front, read when they are shown.
@MainActor
@Observable
public final class TableDetailsModel {
    public private(set) var item: SidebarItem?
    public private(set) var details: [TableDetail] = []
    public private(set) var problem: String?

    public init() {}

    public func load(_ item: SidebarItem, from source: TableDetailing) async {
        // The details of the table before do not stand under the new name.
        if item != self.item {
            self.item = item
            details = []
            problem = nil
        }
        do {
            let read = try await source.tableDetails(table: item.name, schema: item.schema)
            guard self.item == item, !Task.isCancelled else { return }
            details = read
            problem = nil
        } catch {
            guard self.item == item, !Task.isCancelled else { return }
            details = []
            problem = error.localizedDescription
        }
    }

    /// What is shown: the count of the grid is better than the server's estimate.
    public func shown(countedRows: Int?) -> [TableDetail] {
        guard let countedRows, let index = details.firstIndex(where: { $0.key == "rows" }) else { return details }
        var all = details
        all[index].value = String(countedRows)
        return all
    }
}

extension WorkspaceModel {
    /// The table or view in front whose details the right sidebar can show while no row is selected.
    var detailedTable: (item: SidebarItem, grid: TableGridModel, source: TableDetailing)? {
        guard let grid = currentGrid, let item = grid.item, item.kind == .table || item.kind == .view, let source = backend as? TableDetailing else { return nil }
        return (item, grid, source)
    }
}

struct TableDetailsView: View {
    let model: TableDetailsModel
    let item: SidebarItem
    let grid: TableGridModel
    let source: TableDetailing
    let style: AppStyle

    /// Read again for another table, and whenever its rows were read again.
    private struct Moment: Equatable {
        var item: SidebarItem
        var isLoading: Bool
        var total: Int?
    }

    var body: some View {
        let counted = grid.appliedFilters.isEmpty && !grid.totalIsEstimate ? grid.total : nil
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 6) {
                    Image(systemName: item.kind == .view ? "eye" : "tablecells").foregroundStyle(style.secondary)
                    Text(item.name).font(.headline).lineLimit(2).textSelection(.enabled)
                }
                .uiID("tableDetails.name", text: item.name)
                if model.item == item {
                    ForEach(model.shown(countedRows: counted)) { line($0) }
                    if let problem = model.problem {
                        Text("The details could not be read: \(problem)").font(.callout).foregroundStyle(style[.failure])
                            .textSelection(.enabled).uiID("tableDetails.problem", text: problem)
                    }
                }
                Text("Select a row to see its values here.").font(.caption).foregroundStyle(style.secondary).padding(.top, 4)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.bottom, 12)
        }
        .task(id: Moment(item: item, isLoading: grid.isLoading, total: grid.total)) {
            if !grid.isLoading { await model.load(item, from: source) }
        }
        .uiID("tableDetails")
    }

    private func line(_ detail: TableDetail) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(detail.label).font(.caption.weight(.semibold)).foregroundStyle(style.secondary)
            Text(detail.text).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
        .uiID("tableDetails.\(detail.key)", text: detail.text)
    }
}
