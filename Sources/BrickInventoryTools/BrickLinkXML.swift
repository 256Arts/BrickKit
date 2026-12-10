import BrickCore
import Foundation

/// BrickLink's XML formats: mass upload, mass update and wanted lists.
extension BrickLink {
    public enum XMLSource: Sendable {
        /// A file the user picked: an inventory or a wanted list (`MAXPRICE`/`MINQTY` honored).
        case plainOrWanted
        case plain
        case wanted
        /// An order's items (root `ORDER`, `ORDERBATCH` becomes the marker text).
        case order
        /// A store inventory download (`DATEADDED`/`DATELASTSOLD` in BrickLink's EST).
        case store
    }

    public struct XMLImport: Sendable {
        public var lots: [Lot]
        /// From `BASECURRENCYCODE`; USD if the file doesn't say.
        public var currencyCode: String
        public var report: ParseReport
        /// What the lots look like they're for: store downloads and files with lot ids are a store's,
        /// wanted lists a build's, orders a purchase; anything else a collection.
        public var purpose = InventoryPurpose.collection

        /// The imported lots as a new inventory, every lot its own difference base.
        public var inventory: Inventory {
            var inventory = Inventory(lots: lots, currencyCode: currencyCode)
            inventory.recordedPurpose = purpose
            return inventory
        }
    }
}

/// The catalog's XML workarounds, or every known one without a catalog.
private func workarounds(_ catalog: BrickLink.Catalog?) -> BrickLink.XMLWorkarounds {
    catalog?.xmlWorkarounds ?? .all
}

/// Some BrickLink text fields carry angle brackets as entities inside the XML text, so they arrive
/// escaped twice; ampersands are only escaped once. `enabled` comes from the matching `XMLWorkarounds` flag.
private func escapeLtGt(_ s: String, _ enabled: Bool) -> String {
    enabled ? s.replacing("<", with: "&lt;").replacing(">", with: "&gt;") : s
}

private func unescapeLtGt(_ s: String, _ enabled: Bool) -> String {
    enabled ? s.replacing("&lt;", with: "<").replacing("&gt;", with: ">") : s
}

private func currency(_ d: Double) -> String { String(format: "%.3f", finite(d)) }

private func subConditionCode(_ sc: BrickLink.SubCondition) -> String? {
    switch sc { case .incomplete: "I"; case .complete: "C"; case .sealed: "S"; case .none: nil }
}

private func stockroomCode(_ sr: BrickLink.Stockroom) -> String? {
    switch sr { case .a: "A"; case .b: "B"; case .c: "C"; case .none: nil }
}

// MARK: - Import

extension BrickLink {
    /// Reads one of BrickLink's XML documents into lots. Items or colors the catalog doesn't know keep
    /// their raw references in `Lot.incomplete`.
    public static func importXML(_ data: Data, source: XMLSource = .plainOrWanted, catalog: Catalog?,
                                 creationDate: Date? = nil) throws -> XMLImport {
        try importXML(root: XMLReader.parse(data), source: source, catalog: catalog, creationDate: creationDate)
    }

    /// Reads a document that's already parsed, such as one `ORDER` out of an orders download.
    static func importXML(root: XMLElementNode, source: XMLSource, catalog: Catalog?,
                          creationDate: Date? = nil) throws -> XMLImport {
        let expectedRoot = source == .order ? "ORDER" : "INVENTORY"
        guard root.name == expectedRoot else {
            throw InventoryFormatError.notBrickLinkXML(root: root.name, expected: expectedRoot)
        }

        var decoder = BrickLinkItemDecoder(source: source, workarounds: workarounds(catalog))
        var report = ParseReport()
        let lots = try root.elements.filter { $0.name == "ITEM" }.map { node in
            var lot = try decoder.decode(node)
            if let catalog { report.count(catalog.resolve(&lot, creationDate: creationDate)) }
            return lot
        }

        let purpose: InventoryPurpose = switch source {
        case .store: .store
        case .order: .purchase
        case .wanted: .build
        case .plain, .plainOrWanted:
            if lots.contains(where: { $0.lotID != 0 }) { .store }
            else if decoder.sawWantedFields { .build }
            else { .collection }
        }
        return XMLImport(lots: lots, currencyCode: decoder.currencyCode ?? "USD", report: report, purpose: purpose)
    }
}

/// Decodes `<ITEM>` elements one at a time, remembering what applies to the whole document.
private struct BrickLinkItemDecoder {
    let source: BrickLink.XMLSource
    /// `MINQTY`, `MAXPRICE` and `QTYFILLED` only mean something in a wanted list.
    let readsWantedFields: Bool
    let commentsDoubleEscaped: Bool
    let remarksDoubleEscaped: Bool
    /// Order downloads group thousands in `QTY` ("1,752").
    let quantityHasGrouping: Bool

    /// The one `BASECURRENCYCODE` the document uses, once an item has named it.
    private(set) var currencyCode: String?
    private(set) var sawWantedFields = false

    init(source: BrickLink.XMLSource, workarounds: BrickLink.XMLWorkarounds) {
        self.source = source
        readsWantedFields = source == .wanted || source == .plainOrWanted
        commentsDoubleEscaped = workarounds.contains(.doubleEscapedComments)
        remarksDoubleEscaped = workarounds.contains(.doubleEscapedRemarks)
        quantityHasGrouping = source == .order && workarounds.contains(.groupedOrderQuantities)
    }

    private static func count(_ text: String, grouped: Bool) -> Int {
        (grouped ? text.filter { $0 != "," } : text).int
    }

    private static func amount(_ text: String) -> Double { finite(text.double) }

    mutating func decode(_ node: BrickLink.XMLElementNode) throws -> BrickLink.Lot {
        var lot = BrickLink.Lot()
        // Wanted lists leave the condition out when any condition will do.
        if source == .wanted { lot.condition = .any }
        var references = BrickLink.Incomplete()
        references.colorID = 0
        references.categoryID = 0

        for field in node.elements {
            let text = field.text
            if try decodeDocumentField(field.name, text) { continue }
            if decodeWantedField(field.name, text, into: &lot) { continue }
            switch field.name {
            case "ITEMID": references.itemID = text
            case "ITEMTYPE": references.itemTypeID = text.count == 1 ? text.first : nil
            case "COLOR": references.colorID = text.uint32
            case "CATEGORY": references.categoryID = text.uint32

            case "QTY": lot.quantity = Self.count(text, grouped: quantityHasGrouping)
            case "BULK": lot.bulkQuantity = text.int
            case "SALE": lot.sale = text.int
            case "LOTID": lot.lotID = text.uint32
            case "PRICE": lot.price = Self.amount(text)
            case "MYCOST": lot.cost = Self.amount(text)
            case "MYWEIGHT": lot.customWeight = Self.amount(text)
            case let name where name.count == 3 && (name.hasPrefix("TQ") || name.hasPrefix("TP")):
                guard let tier = name.last?.wholeNumberValue, (1 ... 3).contains(tier) else { break }
                if name.hasPrefix("TQ") {
                    lot.tierPrices[tier - 1].quantity = text.int
                } else {
                    lot.tierPrices[tier - 1].price = Self.amount(text)
                }

            case "CONDITION":
                lot.condition = switch text {
                case "N": .new
                case "U": .used
                default: readsWantedFields ? .any : .used
                }
            case "SUBCONDITION":
                lot.subCondition = switch text {
                case "C": .complete
                case "I": .incomplete
                case "M", "S": .sealed
                default: .none
                }
            // STOCKROOM=Y without a STOCKROOMID means the first stockroom.
            case "STOCKROOM": if text == "Y", lot.stockroom == .none { lot.stockroom = .a }
            case "STOCKROOMID":
                lot.stockroom = switch text {
                case "", "A": .a
                case "B": .b
                case "C": .c
                default: .none
                }
            case "RETAIN": lot.retain = text == "Y"

            case "DESCRIPTION": lot.comments = unescapeLtGt(text, commentsDoubleEscaped)
            case "REMARKS": lot.remarks = unescapeLtGt(text, remarksDoubleEscaped)
            case "BUYERUSERNAME": lot.reserved = text

            case "ORDERBATCH" where source == .order: lot.markerText = text
            case "DATEADDED" where source == .store: lot.dateAdded = ESTDate.parse(text)
            case "DATELASTSOLD" where source == .store: lot.dateLastSold = ESTDate.parse(text)
            default: break
            }
        }
        lot.incomplete = references
        return lot
    }

    /// Fields describing the document rather than the lot. Returns whether `name` was one.
    private mutating func decodeDocumentField(_ name: String, _ text: String) throws -> Bool {
        guard name == "BASECURRENCYCODE" else { return false }
        guard !text.isEmpty else { return true }
        if let currencyCode, currencyCode != text { throw BrickLink.InventoryFormatError.multipleCurrencies }
        currencyCode = text
        return true
    }

    /// Wanted-list fields; outside wanted lists they're skipped. Returns whether `name` was one.
    private mutating func decodeWantedField(_ name: String, _ text: String, into lot: inout BrickLink.Lot) -> Bool {
        guard ["MINQTY", "MAXPRICE", "QTYFILLED"].contains(name) else { return false }
        guard readsWantedFields else { return true }
        sawWantedFields = true
        switch name {
        case "MINQTY": lot.quantity = Self.count(text, grouped: true)
        case "QTYFILLED": lot.have = Self.count(text, grouped: true)
        // A downloaded wanted list says -1 when there's no price limit.
        default: lot.price = max(Self.amount(text), 0)
        }
        return true
    }
}

/// Dates in BrickLink store downloads, which are in BrickLink's local time, US Eastern (EST/EDT, daylight
/// saving included): `3/5/2024 2:30:00 PM`, or a bare day `3/5/2024`, which is that day's midnight in New York.
enum ESTDate {
    static let timeZone = TimeZone(identifier: "America/New_York")!

    private static let withTime = Date.ParseStrategy(
        format: """
            \(month: .defaultDigits)/\(day: .defaultDigits)/\(year: .defaultDigits) \
            \(hour: .defaultDigits(clock: .twelveHour, hourCycle: .oneBased)):\(minute: .twoDigits):\(second: .twoDigits) \
            \(dayPeriod: .standard(.abbreviated))
            """,
        locale: Locale(identifier: "en_US_POSIX"), timeZone: timeZone, isLenient: false)

    private static let dayOnly = Date.ParseStrategy(
        format: "\(month: .defaultDigits)/\(day: .defaultDigits)/\(year: .defaultDigits)",
        locale: Locale(identifier: "en_US_POSIX"), timeZone: timeZone, isLenient: false)

    static func parse(_ text: String) -> Date? {
        let text = text.trimmed
        return (try? withTime.parse(text)) ?? (try? dayOnly.parse(text))
    }
}

// MARK: - Export

extension Collection<BrickLink.Lot> {
    /// Lots BrickLink can take: resolved and not excluded.
    private var exportable: [BrickLink.Lot] { filter { $0.incomplete == nil && $0.status != .exclude } }

    /// BrickLink mass-upload XML.
    public func brickLinkXML(catalog: BrickLink.Catalog?) -> String {
        BrickLink.inventoryXML(brickLinkXMLItems(catalog: catalog))
    }

    /// `brickLinkXML`'s `<ITEM>` elements, one per lot.
    public func brickLinkXMLItems(catalog: BrickLink.Catalog?) -> [String] {
        let fixes = workarounds(catalog)
        let doubleEscapedComments = fixes.contains(.doubleEscapedComments)
        let doubleEscapedRemarks = fixes.contains(.doubleEscapedRemarks)
        return exportable.map { lot in
            var xml = XMLWriter()
            xml.startElement("ITEM")
            xml.textElement("ITEMID", lot.itemID)
            xml.textElement("ITEMTYPE", lot.itemTypeID.map(String.init) ?? "")
            xml.textElement("COLOR", String(lot.colorID))
            xml.textElement("CATEGORY", String(lot.categoryID))
            xml.textElement("QTY", String(lot.quantity))
            xml.textElement("PRICE", currency(lot.price))
            xml.textElement("CONDITION", lot.condition == .new ? "N" : "U")
            if lot.bulkQuantity != 1 { xml.textElement("BULK", String(lot.bulkQuantity)) }
            if lot.sale != 0 { xml.textElement("SALE", String(lot.sale)) }
            if !lot.comments.isEmpty { xml.textElement("DESCRIPTION", escapeLtGt(lot.comments, doubleEscapedComments)) }
            if !lot.remarks.isEmpty { xml.textElement("REMARKS", escapeLtGt(lot.remarks, doubleEscapedRemarks)) }
            if lot.retain { xml.textElement("RETAIN", "Y") }
            if !lot.reserved.isEmpty { xml.textElement("BUYERUSERNAME", lot.reserved) }
            if !fuzzyIsNull(lot.cost) { xml.textElement("MYCOST", currency(lot.cost)) }
            if lot.hasCustomWeight { xml.textElement("MYWEIGHT", String(format: "%.4f", finite(lot.weight))) }
            if lot.tierPrices[0].quantity != 0 { writeTiers(lot, &xml) }
            if let sc = subConditionCode(lot.subCondition) { xml.textElement("SUBCONDITION", sc) }
            if let sr = stockroomCode(lot.stockroom) {
                xml.textElement("STOCKROOM", "Y")
                xml.textElement("STOCKROOMID", sr)
            }
            xml.endElement()
            return xml.output
        }
    }

    /// BrickLink wanted-list upload XML. Remarks are always double-escaped.
    public func wantedListXML(wantedListID: String? = nil) -> String {
        BrickLink.inventoryXML(wantedListXMLItems(wantedListID: wantedListID))
    }

    /// `wantedListXML`'s `<ITEM>` elements, one per lot.
    public func wantedListXMLItems(wantedListID: String? = nil) -> [String] {
        exportable.map { lot in
            var xml = XMLWriter()
            xml.startElement("ITEM")
            xml.textElement("ITEMID", lot.itemID)
            xml.textElement("ITEMTYPE", lot.itemTypeID.map(String.init) ?? "")
            xml.textElement("COLOR", String(lot.colorID))
            if lot.quantity != 0 { xml.textElement("MINQTY", String(lot.quantity)) }
            if lot.have != 0 { xml.textElement("QTYFILLED", String(lot.have)) }
            if !fuzzyIsNull(lot.price) { xml.textElement("MAXPRICE", currency(lot.price)) }
            if !lot.remarks.isEmpty { xml.textElement("REMARKS", escapeLtGt(lot.remarks, true)) }
            if lot.condition != .any { xml.textElement("CONDITION", lot.condition == .new ? "N" : "U") }
            if let wantedListID, !wantedListID.isEmpty { xml.textElement("WANTEDLISTID", wantedListID) }
            xml.endElement()
            return xml.output
        }
    }

    /// BrickLink "inventory request" XML for checking which of these lots a store has.
    public func inventoryRequestXML() -> String {
        var xml = XMLWriter()
        xml.startElement("INVENTORY")
        for lot in exportable {
            xml.startElement("ITEM")
            xml.textElement("ITEMID", lot.itemID)
            xml.textElement("ITEMTYPE", lot.itemTypeID.map(String.init) ?? "")
            xml.textElement("COLOR", String(lot.colorID))
            xml.textElement("QTY", String(lot.quantity))
            if lot.status == .extra { xml.textElement("EXTRA", "Y") }
            xml.endElement()
        }
        xml.endElement()
        return xml.output
    }
}

private func writeTiers(_ lot: BrickLink.Lot, _ xml: inout XMLWriter) {
    for i in 0 ..< 3 {
        xml.textElement("TQ\(i + 1)", String(lot.tierPrices[i].quantity))
        xml.textElement("TP\(i + 1)", currency(lot.tierPrices[i].price))
    }
}

/// `qFuzzyIsNull` for doubles.
public func fuzzyIsNull(_ d: Double) -> Bool { abs(d) <= 0.000000000001 }

extension BrickLink.Inventory {
    /// BrickLink mass-update XML for the lots changed since their difference base
    ///. Lots without a base (added since) are skipped — they need a
    /// mass upload. Weight edits stay local: the app edits a lot's total weight while BrickLink's
    /// `MYWEIGHT` is per item, and sending one for the other would silently corrupt the listing.
    public func brickLinkUpdateXML(catalog: BrickLink.Catalog?) -> String {
        BrickLink.inventoryXML(brickLinkUpdateXMLItems(catalog: catalog))
    }

    /// `brickLinkUpdateXML`'s `<ITEM>` elements, one per changed lot.
    public func brickLinkUpdateXMLItems(catalog: BrickLink.Catalog?) -> [String] {
        let fixes = workarounds(catalog)
        let doubleEscapedComments = fixes.contains(.doubleEscapedComments)
        let doubleEscapedRemarks = fixes.contains(.doubleEscapedRemarks)
        let updates = lots.compactMap { lot -> String? in
            guard lot.incomplete == nil, lot.status != .exclude,
                  let base = differenceBase[lot.id], isChanged(lot) else { return nil }

            var xml = XMLWriter()
            xml.startElement("ITEM")
            xml.textElement("LOTID", String(lot.lotID))
            let qdiff = lot.quantity - base.quantity
            if qdiff != 0, lot.quantity > 0 {
                xml.textElement("QTY", (qdiff > 0 ? "+" : "") + String(qdiff))
            } else if qdiff != 0 {
                xml.emptyElement("DELETE")
            }
            if !fuzzyEqual(base.price, lot.price) { xml.textElement("PRICE", currency(lot.price)) }
            if !fuzzyEqual(base.cost, lot.cost) { xml.textElement("MYCOST", currency(lot.cost)) }
            if base.condition != lot.condition { xml.textElement("CONDITION", lot.condition == .new ? "N" : "U") }
            if base.bulkQuantity != lot.bulkQuantity { xml.textElement("BULK", String(lot.bulkQuantity)) }
            if base.sale != lot.sale { xml.textElement("SALE", String(lot.sale)) }
            if base.comments != lot.comments { xml.textElement("DESCRIPTION", escapeLtGt(lot.comments, doubleEscapedComments)) }
            if base.remarks != lot.remarks { xml.textElement("REMARKS", escapeLtGt(lot.remarks, doubleEscapedRemarks)) }
            if base.retain != lot.retain { xml.textElement("RETAIN", lot.retain ? "Y" : "N") }
            let tiersChanged = zip(base.tierPrices, lot.tierPrices).contains {
                $0.quantity != $1.quantity || !fuzzyEqual($0.price, $1.price)
            }
            if tiersChanged { writeTiers(lot, &xml) }
            if base.subCondition != lot.subCondition, let sc = subConditionCode(lot.subCondition) {
                xml.textElement("SUBCONDITION", sc)
            }
            if base.stockroom != lot.stockroom {
                let sr = stockroomCode(lot.stockroom)
                xml.textElement("STOCKROOM", sr != nil ? "Y" : "N")
                if let sr { xml.textElement("STOCKROOMID", sr) }
            }
            xml.endElement()
            return xml.output
        }
        // Lots removed here (deleted, or merged away by Consolidate) are deleted on BrickLink too.
        let deletions = removedStoreLots.map { base -> String in
            var xml = XMLWriter()
            xml.startElement("ITEM")
            xml.textElement("LOTID", String(base.lotID))
            xml.emptyElement("DELETE")
            xml.endElement()
            return xml.output
        }
        return updates + deletions
    }

    /// Store lots in the difference base that are no longer in the inventory.
    public var removedStoreLots: [BrickLink.Lot] {
        let present = Set(lots.map(\.id))
        return differenceBase.values.filter {
            !present.contains($0.id) && $0.lotID != 0 && $0.incomplete == nil && $0.status != .exclude
        }.sorted { $0.lotID < $1.lotID }
    }
}

extension BrickLink {
    /// `<INVENTORY>` around `<ITEM>` elements, exactly as one `XMLWriter` pass would write it.
    public static func inventoryXML(_ items: some Collection<String>) -> String {
        items.isEmpty ? "<INVENTORY/>" : "<INVENTORY>" + items.joined() + "</INVENTORY>"
    }
}
