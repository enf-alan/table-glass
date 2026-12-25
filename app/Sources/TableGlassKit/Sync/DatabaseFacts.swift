import Foundation

/// What Sync Database wants to know about a database before it copies.
public struct DatabaseFacts: Equatable, Sendable {
    public struct Table: Hashable, Codable, Sendable, Comparable {
        /// The schema of PostgreSQL; empty for MySQL.
        public var schema: String
        public var name: String

        /// "orders", or "sales.orders" outside the schema public.
        public var title: String { schema.isEmpty || schema == "public" ? name : "\(schema).\(name)" }
        public static func < (a: Table, b: Table) -> Bool { (a.schema, a.name) < (b.schema, b.name) }
    }

    /// "PostgreSQL 18.7", "MariaDB 11.4.14".
    public var version: String
    public var tables: [Table]
    /// PostgreSQL: what cannot be replaced alone, because `by` is built on it (a view, a foreign key).
    public struct Use: Hashable, Sendable {
        public var used: Table
        public var by: Table
    }
    public var uses: Set<Use> = []

    public init(version: String = "", tables: [Table] = []) {
        self.version = version
        self.tables = tables
    }

    var isMariaDB: Bool { version.localizedCaseInsensitiveContains("mariadb") }
    /// 18 of "PostgreSQL 18.7".
    var major: Int? { version.split(separator: " ").lazy.compactMap { Int($0.prefix { $0.isNumber }) }.first }

    /// Tables, views and the like; partitions come with their table.
    static func query(_ family: DumpFamily) -> String {
        family == .postgres
            ? """
            SELECT n.nspname, c.relname FROM pg_catalog.pg_class c JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
            WHERE c.relkind IN ('r', 'p', 'v', 'm', 'f') AND NOT c.relispartition AND n.nspname <> 'information_schema' AND n.nspname NOT LIKE 'pg\\_%'
            AND NOT EXISTS (SELECT 1 FROM pg_catalog.pg_depend d WHERE d.classid = 'pg_catalog.pg_class'::regclass AND d.objid = c.oid AND d.deptype = 'e')
            ORDER BY 1, 2
            """
            : "SELECT '', table_name FROM information_schema.tables WHERE table_schema = DATABASE() ORDER BY 2"
    }
}

extension DatabaseFacts {
    static let usesQuery = """
        SELECT DISTINCT un.nspname, u.relname, bn.nspname, b.relname FROM (
          SELECT confrelid AS used, conrelid AS by FROM pg_catalog.pg_constraint WHERE contype = 'f' AND conparentid = 0
          UNION SELECT d.refobjid, r.ev_class FROM pg_catalog.pg_depend d JOIN pg_catalog.pg_rewrite r ON r.oid = d.objid
          WHERE d.classid = 'pg_catalog.pg_rewrite'::regclass AND d.refclassid = 'pg_catalog.pg_class'::regclass
        ) x JOIN pg_catalog.pg_class u ON u.oid = x.used JOIN pg_catalog.pg_namespace un ON un.oid = u.relnamespace
        JOIN pg_catalog.pg_class b ON b.oid = x.by JOIN pg_catalog.pg_namespace bn ON bn.oid = b.relnamespace
        WHERE x.used <> x.by AND un.nspname NOT LIKE 'pg\\_%' AND un.nspname <> 'information_schema'
        """

    /// Tables that stay as they are but are built on one that would be replaced.
    func blockers(replacing: Set<Table>) -> Set<Table> {
        Set(uses.filter { replacing.contains($0.used) && !replacing.contains($0.by) }.map(\.by))
    }
}

extension GridValue {
    /// The text of a name.
    var plain: String {
        switch self {
        case .null, .absent: ""
        case .text(let text): text
        case .binary(let data): String(decoding: data, as: UTF8.self)
        default: display
        }
    }
}
