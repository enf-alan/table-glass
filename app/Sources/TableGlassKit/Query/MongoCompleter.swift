import Foundation

/// Suggestions for MongoDB shell statements: collections, and the methods TableGlass understands.
/// Redis commands have no collections, so nothing is suggested there.
enum MongoCompleter {
    static let databaseMethods = [
        "adminCommand(", "createCollection(", "createUser(", "dropDatabase(", "dropUser(", "getCollection(", "getCollectionNames(", "getName(", "getUsers(", "runCommand(", "stats(", "version(",
    ]
    static let collectionMethods = [
        "aggregate(", "bulkWrite(", "countDocuments(", "createIndex(", "createIndexes(", "deleteMany(", "deleteOne(", "distinct(", "drop(", "dropIndex(", "dropIndexes(",
        "estimatedDocumentCount(", "explain(", "find(", "findOne(", "getIndexes(", "insertMany(", "insertOne(", "renameCollection(", "replaceOne(",
        "stats(", "updateMany(", "updateOne(",
    ]
    static let cursorMethods = ["count(", "explain(", "hint(", "limit(", "pretty(", "skip(", "sort(", "toArray("]
    static let starts = ["db", "show collections", "show databases"]

    static func suggestions(text: String, caret: Int, catalog: CompletionCatalog, forced: Bool) -> SQLCompleter.Suggestions? {
        guard catalog.isMongo else { return nil }
        let whole = text as NSString
        let caret = min(max(0, caret), whole.length)
        // Inside a text nothing is suggested. The shell knows ' and " alike, with \ before a quote inside.
        var quote: unichar?
        var index = 0
        while index < caret {
            let sign = whole.character(at: index)
            if let open = quote {
                if sign == 92 { index += 1 } else if sign == open { quote = nil }
            } else if sign == 39 || sign == 34 || sign == 96 { quote = sign }
            index += 1
        }
        guard quote == nil else { return nil }
        var start = caret
        while start > 0, EditorCarets.isWord(whole, start - 1) || whole.character(at: start - 1) == 36 { start -= 1 }
        let typed = whole.substring(with: NSRange(location: start, length: caret - start)).lowercased()
        let names: [String]
        if start > 0, whole.character(at: start - 1) == 46 {
            let before = whole.substring(to: start - 1).trimmingCharacters(in: .whitespacesAndNewlines)
            if before.hasSuffix(")") {
                names = before.range(of: #"getCollection\([^()]*\)$"#, options: .regularExpression) != nil ? collectionMethods : cursorMethods
            } else if before.range(of: #"(^|[^\w.$])db$"#, options: .regularExpression) != nil {
                names = catalog.tables.filter { $0.range(of: #"^[A-Za-z_$][\w$.]*$"#, options: .regularExpression) != nil }.sorted() + databaseMethods
            } else if before.range(of: #"(^|[^\w.$])db\.[\w$.]+$"#, options: .regularExpression) != nil {
                names = collectionMethods
            } else { return nil }
        } else {
            guard forced || !typed.isEmpty else { return nil }
            // Only at the start of a statement.
            let before = whole.substring(to: start).trimmingCharacters(in: .whitespaces)
            guard before.isEmpty || before.hasSuffix(";") || before.hasSuffix("\n") else { return nil }
            names = starts
        }
        let found = names.filter { typed.isEmpty || $0.lowercased().hasPrefix(typed) }
        if found.isEmpty || (found.count == 1 && found[0].lowercased() == typed) { return nil }
        return SQLCompleter.Suggestions(range: NSRange(location: start, length: caret - start), items: Array(found.prefix(SQLCompleter.limit)))
    }
}
