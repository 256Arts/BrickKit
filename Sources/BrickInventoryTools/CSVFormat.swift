import BrickCore
import Foundation

// Spreadsheet (CSV/TSV) inventories. Columns map to `LotField`s, the same columns the lot table shows, so
// values go through the table's own setters; a few columns only identify the item (color number, element id).

extension BrickLink {
    public enum CSV {
        /// What a spreadsheet column holds.
        public enum Column: Hashable, Sendable {
            case ignore
            /// A lot-table column. `.color` takes a color name or number; `.description` the item name.
            case field(LotField)
            /// A BrickLink color number.
            case colorID
            /// A LEGO element id (part color code): names the item and color at once.
            case elementID

            /// The columns a file can be mapped to, in the order a menu lists them.
            public static let choices: [Column] = [.ignore] + importedFields.map(Column.field) + [.colorID, .elementID]

            static let importedFields: [LotField] = [.itemType, .itemID, .description, .color, .condition, .quantity, .have, .bulk,
                                                     .price, .cost, .sale, .weight, .reserved, .remarks, .comments]

            public var title: String {
                switch self {
                case .ignore: String(localized: "Don’t Import")
                case let .field(field): field.title
                case .colorID: String(localized: "Color Number")
                case .elementID: String(localized: "Element ID")
                }
            }

            /// Header spellings, compared without case, accents, spaces or punctuation.
            var headerNames: [String] {
                switch self {
                case .ignore: []
                case .colorID: ["colorid", "colourid", "colorno", "colourno", "colornumber", "colournumber", "colorcode", "blcolorid"]
                case .elementID: ["elementid", "element", "elementno", "elementnumber", "pcc", "partcolorcode"]
                case let .field(field):
                    switch field {
                    case .itemType: ["itemtype", "type", "kind"]
                    case .itemID: ["itemid", "itemno", "itemnumber", "item", "part", "partno", "partnumber", "partid", "setno",
                                   "setnumber", "designid", "number"]
                    case .description: ["description", "name", "itemname", "partname", "title"]
                    case .color: ["color", "colour", "colorname", "colourname"]
                    case .condition: ["condition", "cond", "neworused", "newused", "state"]
                    case .quantity: ["quantity", "qty", "count", "amount", "pieces", "pcs"]
                    case .have: ["have", "qtyfilled", "filled", "owned"]
                    case .bulk: ["bulk", "bulkqty", "bulkquantity", "multiple"]
                    case .price: ["price", "unitprice", "saleprice", "each"]
                    case .cost: ["cost", "unitcost", "mycost", "purchaseprice", "pricepaid", "paid"]
                    case .sale: ["sale", "salepercent", "discount", "discountpercent"]
                    case .weight: ["weight", "customweight", "grams"]
                    case .reserved: ["reserved", "reservedfor", "buyer"]
                    case .remarks: ["remarks", "privateremarks", "notes", "privatenotes", "location", "storage"]
                    case .comments: ["comments", "publiccomments", "publicnotes"]
                    default: []
                    }
                }
            }

            static let byHeaderName: [String: Column] = {
                var table: [String: Column] = [:]
                for column in choices { for name in column.headerNames where table[name] == nil { table[name] = column } }
                return table
            }()
        }

        /// Records split into cells.
        public struct Table: Hashable, Sendable {
            public var rows: [[String]]
            /// More records followed than were asked for.
            public var isTruncated = false
            /// The text ended inside a quoted cell (its rest became that cell).
            public var hasUnterminatedQuote = false
        }

        public struct Options: Hashable, Sendable {
            /// Numbers are read in this locale first (`1.234,50`), then as plain `1234.50`.
            public var locale: Locale
            /// For rows that don't name an item type.
            public var defaultItemType: Character
            /// When the file was written, for catalog renumberings; `nil` applies all of them.
            public var sourceDate: Date?

            public init(locale: Locale = Locale(identifier: "en_US_POSIX"), defaultItemType: Character = "P", sourceDate: Date? = nil) {
                self.locale = locale
                self.defaultItemType = defaultItemType
                self.sourceDate = sourceDate
            }
        }
    }
}

// MARK: - Records

extension BrickLink.CSV {
    /// Splits text into records (RFC 4180: quoted cells may hold delimiters, line breaks and doubled quotes).
    /// Line breaks may be CRLF, LF or CR; blank lines and a leading byte-order mark are skipped. A quote inside an
    /// unquoted cell is kept as text. `limit` stops after that many records.
    public static func records(in text: String, delimiter: Character = ",", limit: Int? = nil) -> Table {
        let separator = delimiter.unicodeScalars.first!
        var scalars = Array(text.unicodeScalars)
        if scalars.first == "\u{FEFF}" { scalars.removeFirst() }
        var table = Table(rows: [])
        var record: [String] = []
        var cell = String.UnicodeScalarView()
        var isQuoted = false, inQuotes = false
        var index = 0

        func endCell() {
            record.append(String(cell))
            cell = String.UnicodeScalarView()
            isQuoted = false
        }
        func endRecord() {
            if record != [""] { table.rows.append(record) } // a blank line
            record = []
        }

        while index < scalars.count {
            let scalar = scalars[index]
            index += 1
            if inQuotes {
                switch scalar {
                case "\"" where index < scalars.count && scalars[index] == "\"":
                    cell.append("\"")
                    index += 1
                case "\"": inQuotes = false
                case "\r":
                    cell.append("\n")
                    if index < scalars.count, scalars[index] == "\n" { index += 1 }
                default: cell.append(scalar)
                }
                continue
            }
            switch scalar {
            case "\"" where cell.isEmpty && !isQuoted:
                inQuotes = true
                isQuoted = true
            case separator: endCell()
            case "\r", "\n":
                if scalar == "\r", index < scalars.count, scalars[index] == "\n" { index += 1 }
                let wasBlank = record.isEmpty && cell.isEmpty && !isQuoted
                endCell()
                endRecord()
                if !wasBlank, let limit, table.rows.count >= limit {
                    table.isTruncated = scalars[index...].contains { $0 != "\r" && $0 != "\n" }
                    return table
                }
            default: cell.append(scalar)
            }
        }
        table.hasUnterminatedQuote = inQuotes
        if !cell.isEmpty || !record.isEmpty || isQuoted {
            endCell()
            endRecord()
        }
        return table
    }

    /// Tab if the first line has one, else semicolon for lines without commas, else comma.
    public static func delimiter(guessingFrom text: String) -> Character {
        let line = text.prefix { $0 != "\n" && $0 != "\r" && $0 != "\r\n" }
        return line.contains("\t") ? "\t" : line.contains(";") && !line.contains(",") ? ";" : ","
    }

    /// The columns a header row names; unknown and repeated ones are ignored.
    public static func columns(forHeader header: [String]) -> [Column] {
        var used = Set<Column>()
        return header.map { title in
            guard let column = Column.byHeaderName[normalized(title)], used.insert(column).inserted else { return .ignore }
            return column
        }
    }

    static func normalized(_ title: String) -> String {
        String(title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).unicodeScalars
            .filter { CharacterSet.alphanumerics.contains($0) && $0.isASCII })
    }
}

// MARK: - Lots

extension BrickLink.CSV {
    /// Lots from data rows (no header). Rows that name no item are skipped. With a catalog, lots are resolved and
    /// counted in the report.
    public static func lots(from rows: some Sequence<[String]>, columns: [Column], options: Options = Options(),
                            catalog: BrickLink.Catalog?) -> (lots: [BrickLink.Lot], report: BrickLink.ParseReport) {
        var report = BrickLink.ParseReport()
        var elements: BrickLink.PartColorCodes?
        let snapshot = BrickLink.ChangelogSnapshot(date: options.sourceDate)
        var lots: [BrickLink.Lot] = []

        for row in rows {
            var draft = LotDraft()
            draft.lot.quantity = 1
            var element: (BrickLink.Item, BrickLink.Color)?
            for (column, cell) in zip(columns, row) {
                let text = cell.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                switch column {
                case .ignore: break
                case .colorID: draft.raw.colorID = UInt32(text) ?? BrickLink.Color.invalidID
                case .elementID:
                    if let catalog, let code = UInt32(text) {
                        if elements == nil { elements = BrickLink.PartColorCodes(catalog: catalog) }
                        element = elements?[code]
                    }
                case let .field(field): read(text, into: field, of: &draft, options: options, catalog: catalog)
                }
            }
            guard element != nil || !draft.raw.itemID.isEmpty else { continue }
            if draft.raw.itemTypeID == nil { draft.raw.itemTypeID = options.defaultItemType }
            var lot = draft.settled()
            if let (item, color) = element {
                lot.reference = .resolved(item, .color(color))
            } else if let catalog {
                report.count(catalog.resolve(&lot, asOf: snapshot))
            }
            lots.append(lot)
        }
        return (lots, report)
    }

    /// Reads a whole file: the delimiter and columns are guessed from the first row.
    public static func inventory(from data: Data, options: Options = Options(),
                                 catalog: BrickLink.Catalog?) -> (inventory: BrickLink.Inventory, report: BrickLink.ParseReport) {
        let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) ?? String(decoding: data, as: UTF8.self)
        let rows = records(in: text, delimiter: delimiter(guessingFrom: text)).rows
        guard let header = rows.first else { return (BrickLink.Inventory(), BrickLink.ParseReport()) }
        let (lots, report) = lots(from: rows.dropFirst(), columns: columns(forHeader: header), options: options, catalog: catalog)
        return (BrickLink.Inventory(lots: lots), report)
    }

    private static func read(_ text: String, into field: BrickLink.LotField, of draft: inout LotDraft, options: Options,
                             catalog: BrickLink.Catalog?) {
        switch field {
        case .itemType: draft.raw.itemTypeID = itemType(text, catalog: catalog)
        case .itemID: draft.raw.itemID = text
        case .description: draft.raw.itemName = text
        case .color:
            if let id = UInt32(text) { draft.raw.colorID = id } else { draft.raw.colorName = text }
        case .condition: if let condition = condition(text) { draft.lot.condition = condition }
        case .reserved, .remarks, .comments, .marker: field.setText(text, on: &draft.lot)
        default: if let value = number(text, locale: options.locale) { field.setNumber(value, on: &draft.lot, base: nil) }
        }
    }

    static let itemTypeNames: [String: Character] = [
        "set": "S", "sets": "S", "part": "P", "parts": "P", "minifigure": "M", "minifigures": "M", "minifig": "M",
        "book": "B", "books": "B", "gear": "G", "catalog": "C", "instruction": "I", "instructions": "I",
        "originalbox": "O", "box": "O", "unsortedlot": "U",
    ]

    static func itemType(_ text: String, catalog: BrickLink.Catalog?) -> Character? {
        if text.count == 1 { return text.uppercased().first }
        let name = normalized(text)
        if let type = catalog?.itemTypes.first(where: { normalized($0.name) == name }) { return type.id }
        return itemTypeNames[name]
    }

    /// N/U, or the word in a few languages.
    static func condition(_ text: String) -> BrickLink.Condition? {
        switch normalized(text) {
        case "n", "new", "neu", "nuevo", "nueva", "neuf", "nieuw", "nuovo", "novo": .new
        case "u", "used", "gebraucht", "usado", "usada", "occasion", "doccasion", "gebruikt", "usato": .used
        default: nil
        }
    }

    /// A number in `locale` (with grouping, currency signs and `%` around it), else in plain notation.
    static func number(_ text: String, locale: Locale) -> Double? {
        let kept = String(text.unicodeScalars.filter { CharacterSet.decimalDigits.contains($0) || ".,-".unicodeScalars.contains($0) })
        guard kept.contains(where: \.isNumber) else { return nil }
        let decimal = locale.decimalSeparator ?? "."
        if decimal != ".", kept.contains(decimal) {
            let grouping = locale.groupingSeparator ?? ""
            let plain = (grouping.isEmpty ? kept : kept.replacing(grouping, with: "")).replacing(decimal, with: ".")
            if let value = Double(plain) { return value }
        }
        return Double(kept.replacing(",", with: ""))
    }
}

// MARK: - Export

extension BrickLink.CSV {
    /// The columns of an export with their (English, unlocalized) headers, which `columns(forHeader:)` maps back.
    public static let exportColumns: [(column: Column, header: String)] = [
        (.field(.itemType), "Item Type"), (.field(.itemID), "Item ID"), (.field(.description), "Name"), (.colorID, "Color ID"),
        (.field(.color), "Color"), (.field(.condition), "Condition"), (.field(.quantity), "Quantity"), (.field(.price), "Price"),
        (.field(.cost), "Cost"), (.field(.bulk), "Bulk"), (.field(.sale), "Sale"), (.field(.comments), "Comments"),
        (.field(.remarks), "Remarks"),
    ]

    static func exportText(_ column: Column, of lot: BrickLink.Lot, purpose: BrickLink.InventoryPurpose) -> String {
        switch column {
        case .ignore, .elementID: ""
        case .colorID: String(lot.colorID)
        case let .field(field):
            switch field {
            case .itemType: lot.itemTypeID.map(String.init) ?? ""
            case .itemID: lot.itemID
            case .description: lot.itemName
            case .color: lot.colorName
            case .condition: purpose == .collection && lot.condition == .any ? "" : lot.condition == .used ? "U" : "N"
            case .quantity: String(lot.quantity)
            case .have: String(lot.have)
            case .bulk: String(lot.bulkQuantity)
            case .sale: String(lot.sale)
            case .price: FieldText.amount(lot.price)
            case .cost: FieldText.amount(lot.cost)
            case .weight: lot.hasCustomWeight ? FieldText.grams(lot.customWeight) : ""
            case .reserved: lot.reserved
            case .remarks: lot.remarks
            case .comments: lot.comments
            default: ""
            }
        }
    }

    static func quoted(_ cell: String) -> String {
        guard cell.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) else { return cell }
        return "\"" + cell.replacing("\"", with: "\"\"") + "\""
    }
}

extension BrickLink.Inventory {
    /// The lots as CSV (CRLF line ends), with a header `CSV.columns(forHeader:)` maps back to the same columns.
    public func csv() -> String {
        typealias CSV = BrickLink.CSV
        let purpose = self.purpose
        let lines = [CSV.exportColumns.map { CSV.quoted($0.header) }]
            + lots.map { lot in CSV.exportColumns.map { CSV.quoted(CSV.exportText($0.column, of: lot, purpose: purpose)) } }
        return lines.map { $0.joined(separator: ",") }.joined(separator: "\r\n") + "\r\n"
    }
}
