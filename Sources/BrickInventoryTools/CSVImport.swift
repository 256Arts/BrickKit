import BrickCore
import Foundation

extension BrickLink {
    /// Spreadsheet (CSV/TSV) import: `tokenize` splits text into records, `guessMapping` proposes
    /// each column's field, `lots(from:mapping:options:catalog:)` builds lots. `inventory(from:)` does all three.
    public enum CSVImport {
        /// The lot property a column supplies.
        public enum Field: CaseIterable, Hashable, Sendable {
            case ignore, itemType, itemID, pcc, colorName, colorID, condition
            case quantity, bulk, price, sale, cost, remarks, comments

            public var title: String {
                switch self {
                case .ignore: String(localized: "Don’t Import")
                case .itemType: String(localized: "Type")
                case .itemID: String(localized: "Item Number")
                case .pcc: String(localized: "Element ID")
                case .colorName: String(localized: "Color")
                case .colorID: String(localized: "Color Number")
                case .condition: String(localized: "New or Used")
                case .quantity: String(localized: "Quantity")
                case .bulk: String(localized: "Bulk Multiple")
                case .price: String(localized: "Unit Price")
                case .sale: String(localized: "Sale %")
                case .cost: String(localized: "Unit Cost")
                case .remarks: String(localized: "Private Remarks")
                case .comments: String(localized: "Public Comments")
                }
            }

            /// Header wordings for this field, compared as `words(_:)`.
            fileprivate var synonyms: [String] {
                switch self {
                case .ignore: []
                case .itemType: ["item type", "type", "kind"]
                case .itemID: ["item id", "item no", "item number", "item", "part", "part no", "part number",
                               "design id", "bricklink id", "set number", "minifig number"]
                case .pcc: ["element id", "element", "element no", "element number", "pcc", "part color code"]
                case .colorName: ["color", "colour", "color name", "colour name"]
                case .colorID: ["color id", "colour id", "color no", "color number", "color code"]
                case .condition: ["condition", "cond", "new used", "new or used", "state"]
                case .quantity: ["quantity", "qty", "count", "amount", "pieces", "pcs"]
                case .bulk: ["bulk", "bulk quantity", "bulk qty", "multiple"]
                case .price: ["price", "unit price", "sale price", "each"]
                case .sale: ["sale", "sale percent", "discount", "discount percent"]
                case .cost: ["cost", "unit cost", "purchase price", "price paid", "paid", "my cost"]
                case .remarks: ["remarks", "private remarks", "notes", "private notes", "location", "storage"]
                case .comments: ["comments", "public comments", "public notes"]
                }
            }
        }

        public struct Options: Hashable, Sendable {
            /// Separators numbers are written with; plain `1234.5` is the fallback.
            public var locale: Locale
            public var firstRowIsHeader: Bool
            /// When the data was written, for following catalog renumberings since.
            public var creationDate: Date
            /// The item type of rows without one.
            public var defaultItemType: Character

            public init(locale: Locale = Locale(identifier: "en_US_POSIX"), firstRowIsHeader: Bool = true,
                        creationDate: Date = .now, defaultItemType: Character = "P") {
                self.locale = locale
                self.firstRowIsHeader = firstRowIsHeader
                self.creationDate = creationDate
                self.defaultItemType = defaultItemType
            }
        }

        public struct Table: Hashable, Sendable {
            public var rows: [[String]]
            /// Records remained after `maxRecords`.
            public var isTruncated = false
            /// The text ended inside a quoted field.
            public var hasUnterminatedQuote = false
        }

        /// RFC 4180 records with any delimiter. CR, LF and CR LF end records; empty lines are dropped.
        /// A field opening with `quote` may hold delimiters, line breaks (kept as LF) and doubled quotes;
        /// other quotes are literal. Scans UTF-8 bytes, which can't split a character: ASCII bytes
        /// never occur inside multi-byte sequences.
        public static func tokenize(_ text: String, delimiter: Character = ",", quote: Character = "\"",
                                    maxRecords: Int? = nil) -> Table {
            let cr: UInt8 = 0x0D, lf: UInt8 = 0x0A
            var bytes = Array(text.utf8)
            if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes.removeFirst(3) } // byte order mark
            let delimiter = Array(String(delimiter).utf8), quote = Array(String(quote).utf8)
            var table = Table(rows: [])
            var i = 0
            func at(_ token: [UInt8]) -> Bool { bytes[i...].starts(with: token) }
            var lineEnds: Bool { i == bytes.count || bytes[i] == cr || bytes[i] == lf }
            func skipBreak() {
                if i < bytes.count, bytes[i] == cr { i += 1 }
                if i < bytes.count, bytes[i] == lf { i += 1 }
            }

            while i < bytes.count {
                if lineEnds { skipBreak(); continue }
                if let maxRecords, table.rows.count >= maxRecords { table.isTruncated = true; break }
                var record: [String] = []
                while true {
                    var field: [UInt8] = []
                    if at(quote) {
                        i += quote.count
                        while true {
                            guard i < bytes.count else { table.hasUnterminatedQuote = true; break }
                            if at(quote) {
                                i += quote.count
                                guard at(quote) else { break }
                                field += quote; i += quote.count
                            } else if bytes[i] == cr {
                                skipBreak(); field.append(lf)
                            } else {
                                field.append(bytes[i]); i += 1
                            }
                        }
                    }
                    while !lineEnds, !at(delimiter) { field.append(bytes[i]); i += 1 }
                    record.append(String(decoding: field, as: UTF8.self))
                    guard at(delimiter) else { break }
                    i += delimiter.count
                }
                skipBreak()
                table.rows.append(record)
            }
            return table
        }

        /// A field per header cell, `.ignore` if none fits. A synonym matching the whole header
        /// outranks one it contains, longer outranks shorter (`Color ID` isn't a color name), and
        /// each field goes to its best column (`Purchase Price` takes cost, leaving price to `Price`).
        public static func guessMapping(header: [String]) -> [Field] {
            var matches: [(score: Int, column: Int, field: Field)] = []
            for (column, cell) in header.enumerated() {
                let have = words(cell)
                for field in Field.allCases {
                    let scores = field.synonyms.map(words).compactMap { want -> Int? in
                        if !have.isEmpty, have.joined() == want.joined() { return 100 + want.count }
                        let contained = have.count > want.count && (0 ... have.count - want.count)
                            .contains { have[$0 ..< $0 + want.count].elementsEqual(want) }
                        return contained ? 10 * want.count : nil
                    }
                    if let best = scores.max() { matches.append((best, column, field)) }
                }
            }
            var mapping = Array(repeating: Field.ignore, count: header.count), used: Set<Field> = []
            for match in matches.sorted(by: { $0.score > $1.score }) // stable: ties keep column order
            where mapping[match.column] == .ignore && used.insert(match.field).inserted {
                mapping[match.column] = match.field
            }
            return mapping
        }

        /// Lowercase, accent-free, singular words (`Colours_ID` → colour, id).
        private static func words(_ text: String) -> [String] {
            text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
                .split { !$0.isLetter && !$0.isNumber }
                .map { $0.count > 3 && $0.hasSuffix("s") && !$0.hasSuffix("ss") ? String($0.dropLast()) : String($0) }
        }

        /// Builds a lot per row. Empty rows are skipped; rows naming no item (neither an item number
        /// nor a known element id) are skipped and counted invalid. With a catalog, lots are resolved
        /// and unresolved ones stay incomplete, counted invalid. A missing quantity means 1.
        public static func lots(from rows: [[String]], mapping: [Field], options: Options = Options(),
                                catalog: Catalog?) -> (lots: [Lot], report: ParseReport) {
            let localized = NumberFormatter()
            localized.locale = options.locale
            localized.numberStyle = .decimal
            func number(_ text: String?) -> Double? {
                guard let text = text?.trimmingCharacters(in: CharacterSet(charactersIn: "+-.,0123456789").inverted),
                      let value = localized.number(from: text)?.doubleValue ?? Double(text), value.isFinite else { return nil }
                return value
            }
            func integer(_ text: String?) -> Int? { number(text).flatMap { abs($0) < 1e15 ? Int($0.rounded()) : nil } }
            func same(_ a: String, _ b: String) -> Bool { a.compare(b, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
            var elements: [UInt32: (Item, Color)]?

            var lots: [Lot] = [], report = ParseReport()
            for row in rows.dropFirst(options.firstRowIsHeader ? 1 : 0) {
                var cell: [Field: String] = [:] // first non-empty column per field
                for (field, text) in zip(mapping, row) {
                    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
                    if field != .ignore, !text.isEmpty, cell[field] == nil { cell[field] = text }
                }
                guard row.contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { continue }

                var lot = Lot()
                if let catalog, let code = cell[.pcc].flatMap({ UInt32($0) }) {
                    elements = elements ?? catalog.partColorCodes()
                    if let hit = elements?[code] { (lot.item, lot.color) = (hit.0, hit.1) }
                }
                if lot.item == nil {
                    guard let itemID = cell[.itemID] else { report.invalidLotCount += 1; continue }
                    var ref = Incomplete()
                    ref.itemID = itemID
                    if let type = cell[.itemType] {
                        ref.itemTypeID = catalog?.itemTypes.first { same($0.name, type) }?.id ?? type.uppercased().first
                    } else {
                        ref.itemTypeID = options.defaultItemType
                    }
                    if let id = cell[.colorID].flatMap({ UInt32($0) }) {
                        ref.colorID = id
                    } else if let name = cell[.colorName] ?? cell[.colorID] {
                        let known = catalog?.colors.first { same($0.name, name) }
                        (ref.colorID, ref.colorName) = (known?.id ?? Color.invalidID, known?.name ?? name)
                    } else {
                        ref.colorID = 0 // (Not Applicable)
                    }
                    lot.incomplete = ref
                }

                let condition = cell[.condition]?.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) ?? ""
                let used = !condition.hasPrefix("unused") && ["u", "gebr", "occ", "2nd", "second"].contains { condition.hasPrefix($0) }
                lot.condition = used ? .used : .new
                lot.quantity = integer(cell[.quantity]) ?? 1
                lot.bulkQuantity = integer(cell[.bulk]) ?? 1
                lot.sale = integer(cell[.sale]) ?? 0
                lot.price = max(0, number(cell[.price]) ?? 0)
                lot.cost = max(0, number(cell[.cost]) ?? 0)
                lot.remarks = cell[.remarks] ?? ""
                lot.comments = cell[.comments] ?? ""

                var result = ResolveResult.direct
                if let catalog, let ref = lot.incomplete {
                    result = catalog.resolve(&lot, creationDate: options.creationDate)
                    if lot.item != nil, lot.color == nil { // unknown color name: keep it
                        lot.incomplete = Incomplete()
                        lot.incomplete?.colorName = ref.colorName
                        result = .failed
                    }
                }
                lots.append(lot)
                report.count(result)
            }
            return (lots, report)
        }

        /// Decodes (UTF-16 with a byte order mark, UTF-8, else Windows-1252), tokenizes and converts a
        /// file, guessing the mapping from the header row if none is given.
        public static func inventory(from data: Data, delimiter: Character = ",", mapping: [Field]? = nil,
                                     options: Options = Options(), catalog: Catalog?,
                                     currencyCode: String = "USD") -> (inventory: Inventory, report: ParseReport) {
            let utf16 = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
            let text = (utf16 ? String(data: data, encoding: .utf16) : nil)
                ?? String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) ?? ""
            let rows = tokenize(text, delimiter: delimiter).rows
            let mapping = mapping ?? guessMapping(header: options.firstRowIsHeader ? rows.first ?? [] : [])
            let (lots, report) = lots(from: rows, mapping: mapping, options: options, catalog: catalog)
            return (Inventory(lots: lots, currencyCode: currencyCode), report)
        }
    }
}

extension BrickLink.Catalog {
    /// The item and color for a LEGO element id (part color code), or `nil`.
    /// Scans every item; use `partColorCodes()` for many lookups.
    public func partColorCode(_ code: UInt32) -> (item: BrickLink.Item, color: BrickLink.Color)? {
        for item in items {
            if let color = item.color(forPCC: code) { return (item, color) }
        }
        return nil
    }

    /// Every part color code (the first item wins, like `partColorCode`).
    public func partColorCodes() -> [UInt32: (BrickLink.Item, BrickLink.Color)] {
        var result: [UInt32: (BrickLink.Item, BrickLink.Color)] = [:]
        for item in items {
            for pcc in item.pccs where result[pcc.code] == nil && pcc.colorIndex < colors.count {
                result[pcc.code] = (item, colors[pcc.colorIndex])
            }
        }
        return result
    }
}
