import BrickCore
import Foundation

extension BrickLink {
    /// A document that parsed as XML but isn't the inventory format it was read as.
    public enum InventoryFormatError: Error, CustomStringConvertible {
        case notBrickStoreXML(root: String)
        case missingInventory
        case unexpectedElement(String, expected: String)
        case multipleCurrencies
        case notBrickLinkXML(root: String, expected: String)

        public var description: String {
            switch self {
            case let .notBrickStoreXML(root):
                "This isn’t a `.bsx` inventory: the document starts with <\(root)>, not <BrickStoreXML>."
            case .missingInventory:
                "This file has no <Inventory> section."
            case let .unexpectedElement(name, expected):
                "Found <\(name)> where only <\(expected)> is allowed."
            case .multipleCurrencies:
                "The lots in this file are priced in different currencies; an inventory can only use one."
            case let .notBrickLinkXML(root, expected):
                "This isn’t BrickLink XML of the expected kind: the document starts with <\(root)>, not <\(expected)>."
            }
        }
    }

    /// Tallies how lots fared against the catalog while a file was read.
    public struct ParseReport: Hashable, Sendable {
        /// Lots whose item or color is still unknown.
        public var invalidLotCount = 0
        /// Lots that only matched after following the changelog (or another fix-up).
        public var fixedLotCount = 0

        public init() {}

        public mutating func count(_ result: ResolveResult) {
            if result == .failed { invalidLotCount += 1 }
            if result == .changelog { fixedLotCount += 1 }
        }
    }
}

// MARK: - Reading

extension BrickLink.Inventory {
    /// Reads a `.bsx` document.
    ///
    /// - Parameters:
    ///   - catalog: resolves item and color references; without one every lot stays `incomplete`.
    ///   - creationDate: when the file was written, used to pick the changelog entries to follow if the
    ///     file doesn't record a changelog id.
    public init(bsx data: Data, catalog: BrickLink.Catalog?, creationDate: Date? = nil) throws {
        var ignored = BrickLink.ParseReport()
        try self.init(bsx: data, catalog: catalog, creationDate: creationDate, report: &ignored)
    }

    public init(bsx data: Data, catalog: BrickLink.Catalog?, creationDate: Date? = nil,
                report: inout BrickLink.ParseReport) throws {
        let document = try XMLReader.parse(data)
        guard BSXReader.rootNames.contains(document.name) else {
            throw BrickLink.InventoryFormatError.notBrickStoreXML(root: document.name)
        }
        guard let inventoryNode = document.elements.first(where: { $0.name == "Inventory" }) else {
            throw BrickLink.InventoryFormatError.missingInventory
        }

        let declaredCurrency = inventoryNode[attribute: "Currency"]?.trimmed ?? ""
        let changelogID = inventoryNode[attribute: "BrickLinkChangelogId"]?.uint32 ?? 0
        let reader = BSXReader(catalog: catalog, changelogID: changelogID, creationDate: creationDate)

        var lots: [BrickLink.Lot] = []
        var bases: [BrickLink.Lot.ID: BrickLink.Lot] = [:]
        for node in inventoryNode.elements {
            guard node.name == "Item" else {
                throw BrickLink.InventoryFormatError.unexpectedElement(node.name, expected: "Item")
            }
            let (lot, base, result) = reader.read(node)
            if catalog != nil { report.count(result) }
            lots.append(lot)
            bases[lot.id] = base
        }

        self.init(lots: lots, currencyCode: declaredCurrency.isEmpty ? "USD" : declaredCurrency)
        isLegacyCurrency = declaredCurrency.isEmpty
        differenceBase = bases
        recordedPurpose = inventoryNode[attribute: "Purpose"].flatMap(BrickLink.InventoryPurpose.init(rawValue:))
        guiState = document.elements.filter { $0.name == "GuiState" }
    }

    public init(contentsOfBSX url: URL, catalog: BrickLink.Catalog?, report: inout BrickLink.ParseReport) throws {
        let data = try Data(contentsOf: url)
        let saved = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        try self.init(bsx: data, catalog: catalog, creationDate: saved, report: &report)
        fileURL = url
    }
}

/// Turns `<Item>` elements into lots. Item elements and `DifferenceBaseValues` attributes share one
/// vocabulary, so both go through `assignments`.
private struct BSXReader {
    /// BrickStock renamed the root element for a while; both spellings are valid `.bsx` documents.
    static let rootNames: Set<String> = ["BrickStoreXML", "BrickStockXML"]

    let catalog: BrickLink.Catalog?
    let changelogID: UInt32
    let creationDate: Date?

    /// A lot while its values arrive in any order; values that depend on others wait in here.
    struct Draft {
        var lot = BrickLink.Lot()
        var references = BrickLink.Incomplete()
        /// `TotalWeight` needs the final quantity before it can become a per-unit weight.
        var totalWeight: Double?
        /// Pre-2021 files store the difference base as `OrigQty` / `OrigPrice`.
        var legacyQuantity: Int?
        var legacyPrice: Double?

        mutating func settle() -> BrickLink.Lot {
            lot.incomplete = references
            if let totalWeight { lot.totalWeight = totalWeight }
            return lot
        }
    }

    typealias Assignment = @Sendable (inout Draft, String) -> Void

    static let assignments: [String: Assignment] = {
        @Sendable func number(_ s: String) -> Double { finite(s.double) }
        @Sendable func status(_ s: String) -> BrickLink.Status {
            switch s.trimmed { case "X": .exclude; case "E": .extra; default: .include }
        }
        @Sendable func condition(_ s: String) -> BrickLink.Condition {
            switch s.trimmed { case "N": .new; case "X": .any; default: .used }
        }
        @Sendable func subCondition(_ s: String) -> BrickLink.SubCondition {
            switch s.trimmed { case "C": .complete; case "I": .incomplete; case "M": .sealed; default: .none }
        }
        @Sendable func stockroom(_ s: String) -> BrickLink.Stockroom {
            // BrickStock wrote a bare <Stockroom/> before there were three of them.
            switch s.trimmed { case "", "A": .a; case "B": .b; case "C": .c; default: .none }
        }

        var table: [String: Assignment] = [
            // What the lot is, kept raw until the catalog has had its say.
            "ItemID": { $0.references.itemID = $1 },
            "ItemTypeID": { $0.references.itemTypeID = $1.count == 1 ? $1.first : nil },
            "ItemTypeName": { $0.references.itemTypeName = $1 },
            "ItemName": { $0.references.itemName = $1 },
            "ColorID": { $0.references.colorID = $1.uint32 },
            "ColorName": { $0.references.colorName = $1 },
            "CategoryID": { $0.references.categoryID = $1.uint32 },
            "CategoryName": { $0.references.categoryName = $1 },

            "Status": { $0.lot.status = status($1) },
            "Condition": { $0.lot.condition = condition($1) },
            "SubCondition": { $0.lot.subCondition = subCondition($1) },
            "Stockroom": { $0.lot.stockroom = stockroom($1) },

            "Qty": { $0.lot.quantity = $1.int },
            "Have": { $0.lot.have = $1.int },
            "Bulk": { $0.lot.bulkQuantity = $1.int },
            "Sale": { $0.lot.sale = $1.int },
            "LotID": { $0.lot.lotID = $1.uint32 },
            "Price": { $0.lot.price = number($1) },
            "Cost": { $0.lot.cost = number($1) },
            "TotalWeight": { $0.totalWeight = $1.double },

            "Comments": { $0.lot.comments = $1 },
            "Remarks": { $0.lot.remarks = $1 },
            "Reserved": { $0.lot.reserved = $1 },
            // Written as an empty element when set; base values spell it Y/N.
            "Retain": { $0.lot.retain = $1.isEmpty || $1 == "Y" },

            "MarkerText": { $0.lot.markerText = $1 },
            "MarkerColor": { $0.lot.markerColor = BrickLink.RGBA(hex: $1) },
            "DateAdded": { $0.lot.dateAdded = ISODate.parse($1) },
            "DateLastSold": { $0.lot.dateLastSold = ISODate.parse($1) },

            "OrigQty": { $0.legacyQuantity = $1.int },
            "OrigPrice": { $0.legacyPrice = number($1) },
        ]
        for tier in 0 ..< 3 {
            table["TQ\(tier + 1)"] = { $0.lot.tierPrices[tier].quantity = $1.int }
            table["TP\(tier + 1)"] = { $0.lot.tierPrices[tier].price = number($1) }
        }
        return table
    }()

    /// The lot, the values to diff it against, and how its references resolved.
    func read(_ item: BrickLink.XMLElementNode) -> (BrickLink.Lot, BrickLink.Lot, BrickLink.ResolveResult) {
        var draft = Draft()
        var baseAttributes: [(name: String, value: String)] = []
        for child in item.elements {
            if child.name == "DifferenceBaseValues" {
                baseAttributes = child.attributes
            } else {
                Self.assignments[child.name]?(&draft, child.text)
            }
        }
        var lot = draft.settle()

        // The base starts out as the lot itself (same identity, per-unit weight) and takes whatever
        // the file says was different.
        var baseDraft = Draft(lot: lot, references: draft.references)
        if let quantity = draft.legacyQuantity { baseDraft.lot.quantity = quantity }
        if let price = draft.legacyPrice { baseDraft.lot.price = price }
        for (name, value) in baseAttributes { Self.assignments[name]?(&baseDraft, value) }
        var base = baseDraft.settle()

        guard let catalog else { return (lot, base, .failed) }
        let result = catalog.resolve(&lot, changelogID: changelogID, creationDate: creationDate)
        if baseDraft.references == draft.references {
            base.item = lot.item
            base.color = lot.color
            base.incomplete = lot.incomplete
        } else {
            catalog.resolve(&base, changelogID: changelogID, creationDate: creationDate)
        }
        return (lot, base, result)
    }
}

// MARK: - Writing

extension BrickLink.Inventory {
    /// Writes a `.bsx` file, byte-compatible with other `.bsx` writers.
    ///
    /// - Parameter changelogID: the catalog's `latestChangelogID`, so a later load can apply
    ///   catalog changes made after this save. 0 omits it (the format always includes it).
    public func bsxData(changelogID: UInt32) -> Data {
        var xml = XMLWriter(indent: 1)
        xml.startDocument()
        xml.startElement("BrickStoreXML")
        var inventoryAttributes = [(name: "Currency", value: isLegacyCurrency ? "USD" : currencyCode)]
        if changelogID != 0 { inventoryAttributes.append(("BrickLinkChangelogId", String(changelogID))) }
        // Our addition; other `.bsx` readers ignore it.
        if let recordedPurpose { inventoryAttributes.append(("Purpose", recordedPurpose.rawValue)) }
        xml.startElement("Inventory", attributes: inventoryAttributes)

        for lot in lots {
            let base = differenceBase(for: lot)
            var baseValues: [(name: String, value: String)] = []
            xml.startElement("Item")

            /// Emits one value of the lot. `omitting` leaves the element out while the value equals it;
            /// `diffed: false` marks descriptive values that never go into `DifferenceBaseValues`; `flag`
            /// writes a bare element whose presence is the value.
            func field<Value: Equatable>(_ name: String, _ value: (BrickLink.Lot) -> Value, _ text: (Value) -> String,
                                         omitting omitted: Value? = nil, diffed: Bool = true, flag: Bool = false) {
                let current = value(lot)
                switch (omitted.map { $0 == current } ?? false, flag) {
                case (true, _): break
                case (false, true): xml.emptyElement(name)
                case (false, false): xml.textElement(name, text(current))
                }
                guard diffed, case let previous = value(base), previous != current else { return }
                baseValues.append((name, text(previous)))
            }
            let int: (Int) -> String = { "\($0)" }
            let currency: (Double) -> String = { String(format: "%.3f", finite($0)) }
            let string: (String) -> String = { $0 }

            field("ItemID", \.itemID, string)
            field("ItemTypeID", \.itemTypeID, { c in
                c.flatMap { $0.asciiValue.map { (0x20 ..< 0x7f).contains($0) } == true ? String($0) : nil } ?? ""
            })
            field("ColorID", \.colorID, { String($0) })
            field("ItemName", \.itemName, string, diffed: false)
            field("ItemTypeName", \.itemTypeName, string, diffed: false)
            field("ColorName", \.colorName, string, diffed: false)
            field("CategoryID", \.categoryID, { String($0) }, diffed: false)
            field("CategoryName", \.categoryName, string, diffed: false)
            field("Status", \.status, { switch $0 { case .include: "I"; case .exclude: "X"; case .extra: "E" } })
            field("Qty", \.quantity, int)
            field("Have", \.have, int, omitting: 0) // Our addition; other `.bsx` readers skip it
            field("Price", \.price, currency)
            field("Condition", \.condition, { switch $0 { case .new: "N"; case .used: "U"; case .any: "X" } })
            field("SubCondition", \.subCondition, {
                switch $0 { case .incomplete: "I"; case .complete: "C"; case .sealed: "M"; case .none: "N" }
            }, omitting: BrickLink.SubCondition.none)
            field("Bulk", \.bulkQuantity, int, omitting: 1)
            field("Sale", \.sale, int, omitting: 0)
            field("Cost", \.cost, currency, omitting: 0)
            field("Comments", \.comments, string, omitting: "")
            field("Remarks", \.remarks, string, omitting: "")
            field("Reserved", \.reserved, string, omitting: "")
            field("LotID", \.lotID, { String($0) }, omitting: 0)
            for i in 0 ..< 3 {
                field("TQ\(i + 1)", { $0.tierPrices[i].quantity }, int, omitting: 0)
                field("TP\(i + 1)", { $0.tierPrices[i].price }, currency, omitting: 0)
            }
            field("Retain", \.retain, { $0 ? "Y" : "N" }, omitting: false, flag: true)
            field("Stockroom", \.stockroom, {
                switch $0 { case .a: "A"; case .b: "B"; case .c: "C"; case .none: "N" }
            }, omitting: BrickLink.Stockroom.none)
            if lot.hasCustomWeight {
                field("TotalWeight", \.totalWeight, { String(format: "%.4f", finite($0)) })
            }
            if !lot.markerText.isEmpty { field("MarkerText", \.markerText, string, diffed: false) }
            if let color = lot.markerColor { xml.textElement("MarkerColor", color.hexName) }
            if let date = lot.dateAdded { xml.textElement("DateAdded", ISODate.string(date)) }
            if let date = lot.dateLastSold { xml.textElement("DateLastSold", ISODate.string(date)) }

            if !baseValues.isEmpty { xml.emptyElement("DifferenceBaseValues", attributes: baseValues) }
            xml.endElement() // Item
        }
        xml.endElement() // Inventory

        if guiState.isEmpty {
            xml.emptyElement("GuiState", attributes: [("Application", "BrickStore"), ("Version", "2")])
        } else {
            for state in guiState { xml.write(state) }
        }
        xml.endDocument()
        return Data(xml.output.utf8)
    }

    /// Atomically writes a `.bsx` file and remembers its URL.
    public mutating func writeBSX(to url: URL, changelogID: UInt32) throws {
        try bsxData(changelogID: changelogID).write(to: url, options: .atomic)
        fileURL = url
    }
}

// MARK: - Value parsing helpers (0 when invalid)

extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var int: Int { Int(trimmed) ?? 0 }
    var uint32: UInt32 { UInt32(trimmed) ?? 0 }
    var double: Double { Double(trimmed) ?? 0 }
}

extension BrickLink.RGBA {
    /// Parses `#RGB`, `#RRGGBB` and `#AARRGGBB`.
    init?(hex: String) {
        guard hex.first == "#" else { return nil }
        let digits = Array(hex.dropFirst())
        guard digits.allSatisfy(\.isHexDigit) else { return nil }
        let values = digits.map { UInt8($0.hexDigitValue!) }
        switch values.count {
        case 3: self.init(red: values[0] * 17, green: values[1] * 17, blue: values[2] * 17, alpha: 255)
        case 6: self.init(red: values[0] << 4 | values[1], green: values[2] << 4 | values[3], blue: values[4] << 4 | values[5], alpha: 255)
        case 8: self.init(red: values[2] << 4 | values[3], green: values[4] << 4 | values[5], blue: values[6] << 4 | values[7],
                          alpha: values[0] << 4 | values[1])
        default: return nil
        }
    }

    /// `#rrggbb`.
    var hexName: String { String(format: "#%02x%02x%02x", red, green, blue) }
}

/// ISO 8601 date-times: written as UTC `yyyy-MM-ddTHH:mm:ssZ`; read with optional seconds,
/// fraction and zone (local time if none).
enum ISODate {
    static func string(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: .gmt))
    }

    static func parse(_ s: String) -> Date? {
        let pattern = /^(\d{4})-(\d{2})-(\d{2})(?:[T ](\d{2}):(\d{2})(?::(\d{2})(?:[.,](\d+))?)?)?\s*(Z|[+-]\d{2}(?::?\d{2})?)?$/
        guard let m = s.trimmed.wholeMatch(of: pattern) else { return nil }
        var c = DateComponents()
        c.year = Int(m.1); c.month = Int(m.2); c.day = Int(m.3)
        c.hour = m.4.flatMap { Int($0) } ?? 0
        c.minute = m.5.flatMap { Int($0) } ?? 0
        c.second = m.6.flatMap { Int($0) } ?? 0
        if let fraction = m.7 { c.nanosecond = Int((Double("0." + fraction) ?? 0) * 1e9) }
        var calendar = Calendar(identifier: .gregorian)
        if let zone = m.8 {
            if zone == "Z" {
                calendar.timeZone = .gmt
            } else {
                let sign = zone.first == "-" ? -1 : 1
                let digits = zone.dropFirst().filter(\.isNumber)
                let hours = Int(digits.prefix(2)) ?? 0, minutes = Int(digits.dropFirst(2)) ?? 0
                calendar.timeZone = TimeZone(secondsFromGMT: sign * (hours * 3600 + minutes * 60)) ?? .gmt
            }
        } else {
            calendar.timeZone = .current
        }
        return calendar.date(from: c)
    }
}
