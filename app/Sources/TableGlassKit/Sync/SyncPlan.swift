import Foundation

/// What a sync would do, read from both sides before anything is written.
public struct SyncPlan: Equatable, Sendable {
    public enum Action: String, Codable, Sendable { case replace = "Replace", create = "Create", kept = "Kept" }
    public struct Line: Equatable, Sendable {
        public var table: DatabaseFacts.Table
        public var action: Action
    }
    public struct Item: Equatable, Sendable {
        public var unit: SyncUnit
        /// Empty for dump files, whose tables are not known before they are read.
        public var lines: [Line] = []
        /// Why this database cannot be copied as it is ticked.
        public var problem: String?
        /// Tables of the source that solve the problem when they are copied too.
        public var dependents: Set<DatabaseFacts.Table> = []
        func count(_ action: Action) -> Int { lines.count { $0.action == action } }
    }

    public var items: [Item] = []
    public var isBlocked: Bool { items.contains { $0.problem != nil } }
    /// The tables that would be written over, "database.table".
    public var replaced: Set<String> {
        Set(items.flatMap { item in item.lines.filter { $0.action == .replace }.map { "\(item.unit.target).\($0.table.title)" } })
    }

    public static func make(_ job: SyncJob) async throws -> SyncPlan {
        var plan = SyncPlan()
        var known: [String] = []
        if let target = job.to.connection { known = try await job.services.databases(target) }
        for var unit in job.units {
            var item = Item(unit: unit)
            var source = DatabaseFacts()
            if let from = job.from.connection, unit.file == nil {
                source = try await job.services.facts(from, unit.source)
                if let tables = unit.tables, let gone = tables.first(where: { !source.tables.contains($0) }) {
                    item.problem = "\(unit.source) no longer has the table \(gone.title)."
                }
            }
            if let target = job.to.connection {
                if let from = job.from.connection, same(from, target), unit.source == unit.target {
                    item.problem = "\(unit.source) cannot be copied onto itself."
                    plan.items.append(item)
                    continue
                }
                let exists = known.contains(unit.target)
                if !exists, !unit.creates { item.problem = "\(target.title) has no database \(unit.target)." }
                unit.creates = !exists
                item.unit = unit
                // A new database is judged by the server it will be on.
                let place = exists ? unit.target : (known.contains(target.database) ? target.database : known.first ?? target.database)
                var there = try await job.services.facts(target, place)
                if !exists { there.tables = []; there.uses = [] }
                if job.family == .postgres, let new = source.major, let old = there.major, old < new {
                    item.problem = "\(target.title) runs \(there.version), older than \(source.version). A newer database cannot be copied to an older server."
                }
                let copied = Set(unit.tables ?? source.tables)
                if unit.file == nil {
                    item.lines = copied.union(there.tables).sorted().map {
                        Line(table: $0, action: !copied.contains($0) ? .kept : there.tables.contains($0) ? .replace : .create)
                    }
                    let blockers = there.blockers(replacing: copied.intersection(there.tables))
                    if item.problem == nil, !blockers.isEmpty {
                        // A table that is added can have others built on it in turn.
                        var all = copied, new = blockers
                        while !new.isEmpty {
                            all.formUnion(new)
                            new = there.blockers(replacing: all.intersection(there.tables))
                        }
                        let missing = all.subtracting(copied)
                        let names = blockers.sorted().map(\.title).joined(separator: ", ")
                        if missing.isSubset(of: source.tables) {
                            item.dependents = missing
                            item.problem = "\(names) in \(unit.target) \(blockers.count == 1 ? "is" : "are") built on tables that would be replaced. Add them to go on."
                        } else {
                            item.problem = "\(names) in \(unit.target) \(blockers.count == 1 ? "is" : "are") built on tables that would be replaced, and the source does not have all of them. Drop them in \(unit.target) first."
                        }
                    }
                }
            } else if unit.file != nil {
                item.problem = "A dump file is copied to a server, not to a folder."
            }
            plan.items.append(item)
        }
        return plan
    }

    /// The same server, also when it was saved twice.
    static func same(_ a: SavedConnection, _ b: SavedConnection) -> Bool {
        if a.id == b.id { return true }
        func host(_ connection: SavedConnection) -> String {
            let name = connection.host.trimmingCharacters(in: .whitespaces).lowercased()
            return ["", "localhost", "::1"].contains(name) ? "127.0.0.1" : name
        }
        return host(a) == host(b) && a.port == b.port && a.ssh.isEnabled == b.ssh.isEnabled && a.ssh.host == b.ssh.host
    }
}
