import Foundation

/// An Excel workbook, written row by row: one sheet for each table.
final class ExcelFile {
    /// What a sheet and a cell of Excel hold at most.
    static let longestSheet = 1_048_576
    static let longestText = 32_767
    static let mostColumns = 16_384

    private let zip: ZipFile
    private let longestSheet: Int
    private var sheets: [String] = []
    private var columns: [String] = []
    private var title = ""
    private var part = 1
    private var line = 0
    /// How many values were longer than a cell can be, and were cut.
    private(set) var cut = 0

    init(_ handle: FileHandle, longestSheet: Int = ExcelFile.longestSheet) {
        zip = ZipFile(handle)
        self.longestSheet = longestSheet
    }

    func startSheet(_ title: String, columns: [String]) throws {
        guard columns.count <= Self.mostColumns else {
            throw ConnectionFailure("An Excel sheet holds \(Self.mostColumns.formatted()) columns; \(title) has \(columns.count.formatted()). Export as CSV instead.")
        }
        self.title = title
        self.columns = columns
        part = 1
        try openSheet()
    }

    private func openSheet() throws {
        sheets.append(Self.sheetName(part == 1 ? title : "\(title) \(part)", taken: sheets))
        line = 0
        try zip.begin("xl/worksheets/sheet\(sheets.count).xml")
        // The first row, with the names, stays in view.
        try zip.write(Data("""
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetViews><sheetView workbookViewId="0"><pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/></sheetView></sheetViews><sheetFormatPr defaultColWidth="16" defaultRowHeight="15"/><sheetData>
        """.utf8))
        try writeRow(columns.map { .text($0) }, style: " s=\"1\"")
    }

    private func closeSheet() throws {
        try zip.write(Data("</sheetData></worksheet>".utf8))
        try zip.endEntry()
    }

    func add(_ rows: [[GridValue?]]) throws {
        for row in rows {
            // More rows than a sheet holds go on in the next one.
            if line >= longestSheet {
                try closeSheet()
                part += 1
                try openSheet()
            }
            try writeRow(row, style: "")
        }
    }

    func endSheet() throws { try closeSheet() }

    private func writeRow(_ row: [GridValue?], style: String) throws {
        line += 1
        var out = "<row r=\"\(line)\">"
        for (index, value) in row.enumerated() { out += cell(value, Self.letters(index) + "\(line)", style) }
        try zip.write(Data((out + "</row>\n").utf8))
    }

    private func cell(_ value: GridValue?, _ place: String, _ style: String) -> String {
        switch value {
        case nil, .null?, .absent?:
            return ""
        case .bool(let on)?:
            return "<c r=\"\(place)\"\(style) t=\"b\"><v>\(on ? 1 : 0)</v></c>"
        case .number(let text)? where Self.isExact(text):
            return "<c r=\"\(place)\"\(style)><v>\(text)</v></c>"
        case let value?:
            var text = value.copyText
            if text.utf16.count > Self.longestText {
                cut += 1
                text = Self.shortened(text)
            }
            return "<c r=\"\(place)\"\(style) t=\"inlineStr\"><is><t xml:space=\"preserve\">\(Self.escaped(text))</t></is></c>"
        }
    }

    func end() throws {
        let main = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
        let office = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
        let package = "http://schemas.openxmlformats.org/package/2006"
        let kind = "application/vnd.openxmlformats-officedocument.spreadsheetml"
        let head = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>\n"
        let numbers = sheets.indices.map { $0 + 1 }
        try zip.add("xl/styles.xml", head + """
        <styleSheet xmlns="\(main)"><fonts count="2"><font><sz val="12"/><name val="Calibri"/></font><font><b/><sz val="12"/><name val="Calibri"/></font></fonts><fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills><borders count="1"><border/></borders><cellStyleXfs count="1"><xf/></cellStyleXfs><cellXfs count="2"><xf xfId="0"/><xf fontId="1" applyFont="1" xfId="0"/></cellXfs></styleSheet>
        """)
        try zip.add("xl/workbook.xml", head + "<workbook xmlns=\"\(main)\" xmlns:r=\"\(office)\"><sheets>"
            + zip2(numbers, sheets).map { "<sheet name=\"\(Self.escaped($1))\" sheetId=\"\($0)\" r:id=\"rId\($0)\"/>" }.joined() + "</sheets></workbook>")
        try zip.add("xl/_rels/workbook.xml.rels", head + "<Relationships xmlns=\"\(package)/relationships\">"
            + numbers.map { "<Relationship Id=\"rId\($0)\" Type=\"\(office)/worksheet\" Target=\"worksheets/sheet\($0).xml\"/>" }.joined()
            + "<Relationship Id=\"rId\(sheets.count + 1)\" Type=\"\(office)/styles\" Target=\"styles.xml\"/></Relationships>")
        try zip.add("_rels/.rels", head + "<Relationships xmlns=\"\(package)/relationships\"><Relationship Id=\"rId1\" Type=\"\(office)/officeDocument\" Target=\"xl/workbook.xml\"/></Relationships>")
        try zip.add("[Content_Types].xml", head + "<Types xmlns=\"\(package)/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/><Override PartName=\"/xl/workbook.xml\" ContentType=\"\(kind).sheet.main+xml\"/><Override PartName=\"/xl/styles.xml\" ContentType=\"\(kind).styles+xml\"/>"
            + numbers.map { "<Override PartName=\"/xl/worksheets/sheet\($0).xml\" ContentType=\"\(kind).worksheet+xml\"/>" }.joined() + "</Types>")
        try zip.end()
    }

    private func zip2(_ a: [Int], _ b: [String]) -> [(Int, String)] { Array(Swift.zip(a, b)) }

    // MARK: Names and values

    /// 0 is A, 25 is Z, 26 is AA.
    static func letters(_ index: Int) -> String {
        var out = ""
        var rest = index + 1
        while rest > 0 {
            out = String(UnicodeScalar(UInt8(65 + (rest - 1) % 26))) + out
            rest = (rest - 1) / 26
        }
        return out
    }

    /// Excel counts in doubles: a number with more than 15 digits would come back changed, so it is written as text.
    static func isExact(_ text: String) -> Bool {
        guard text.range(of: #"^-?[0-9]+(\.[0-9]+)?([eE][+-]?[0-9]+)?$"#, options: .regularExpression) != nil,
              let value = Double(text), value.isFinite else { return false }
        let digits = text.prefix { $0 != "e" && $0 != "E" }.filter(\.isNumber).drop { $0 == "0" }
        return digits.count <= 15
    }

    /// Cut at a whole character.
    static func shortened(_ text: String) -> String {
        var units = 0
        return String(text.prefix { character in
            units += character.utf16.count
            return units <= longestText
        })
    }

    static func escaped(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.utf8.count)
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "\r": out += "_x000D_"
            // XML has no way to write these; Excel has its own.
            case _ where scalar.value < 32 && scalar != "\n" && scalar != "\t", "\u{FFFE}", "\u{FFFF}":
                out += String(format: "_x%04X_", scalar.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    /// At most 31 characters, none of []:*?/\, no quote at an end, and not twice in one book.
    static func sheetName(_ title: String, taken: [String]) -> String {
        var name = String(title.map { "[]:*?/\\".contains($0) || $0.isNewline ? "_" : $0 })
        while name.hasPrefix("'") { name.removeFirst() }
        while name.hasSuffix("'") { name.removeLast() }
        if name.isEmpty { name = "Sheet" }
        let used = Set(taken.map { $0.lowercased() })
        var made = fitting(name, ending: "")
        var number = 2
        while used.contains(made.lowercased()) || made.lowercased() == "history" {
            made = fitting(name, ending: " \(number)")
            number += 1
        }
        return made
    }

    private static func fitting(_ name: String, ending: String) -> String {
        var units = ending.utf16.count
        return String(name.prefix { character in
            units += character.utf16.count
            return units <= 31
        }) + ending
    }
}
