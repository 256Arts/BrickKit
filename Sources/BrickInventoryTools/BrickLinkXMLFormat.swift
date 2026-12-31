import BrickCore
import Foundation

// BrickLink's XML: store downloads and mass uploads (`INVENTORY`), mass updates, wanted lists, inventory
// requests and order downloads (`ORDER`). One table (`BrickLinkXMLField.all`, in lot-table column order) maps
// each `ITEM` element to a lot; every document is read and written by walking it. BrickLink ignores
// element order, so documents follow the table.

extension BrickLink {
    /// Which BrickLink document an import expects.
    public enum XMLSource: Sendable {
        /// An `INVENTORY`, wanted list or not: a wanted-list element anywhere makes it one.
        case plainOrWanted
        /// An `INVENTORY` of lots (mass upload file, store download).
        case plain
        /// A wanted list (`MINQTY`, `MAXPRICE`, `QTYFILLED`).
        case wanted
        /// An order download: `ORDER` (or `ORDERS` of them).
        case order
        /// The user's own store download.
        case store
    }

    /// What an import read.
    public struct XMLImport: Sendable {
        public var lots: [Lot]
        public var currencyCode: String
        public var report: ParseReport
        /// What the lots look like they're for.
        public var purpose = InventoryPurpose.collection

        public init(lots: [Lot], currencyCode: String = "USD", report: ParseReport = ParseReport(),
                    purpose: InventoryPurpose = .collection) {
            self.lots = lots
            self.currencyCode = currencyCode
            self.report = report
            self.purpose = purpose
        }

        /// The lots as a new inventory that records the purpose.
        public var inventory: Inventory {
            var inventory = Inventory(lots: lots, currencyCode: currencyCode)
            inventory.recordedPurpose = purpose
            return inventory
        }
    }
}

/// The BrickLink XML documents a field takes part in.
struct BrickLinkDocuments: OptionSet, Sendable {
    let rawValue: Int
    /// Mass upload files and store downloads (also what orders and plain imports read).
    static let inventory = Self(rawValue: 1 << 0)
    /// Mass update: changed values of existing store lots.
    static let update = Self(rawValue: 1 << 1)
    static let wanted = Self(rawValue: 1 << 2)
    /// An inventory request (what a set needs, to find sellers).
    static let request = Self(rawValue: 1 << 3)
    /// Order downloads only.
    static let order = Self(rawValue: 1 << 4)
}

/// One `ITEM` element.
struct BrickLinkXMLField: Sendable {
    struct WriteContext {
        var document: BrickLinkDocuments
        var workarounds: BrickLink.XMLWorkarounds
        /// Mass update: the lot's difference base. Values are spelled out (`N`, `0`, empty) rather than left out.
        var base: BrickLink.Lot?
        var wantedListID: String?
    }

    struct ReadContext {
        var workarounds: BrickLink.XMLWorkarounds
        var allowsGrouping: Bool
    }

    let name: String
    /// The lot-table column the element shows; mass updates send the elements of changed columns.
    let column: BrickLink.LotField?
    let documents: BrickLinkDocuments
    /// The element text, or `nil` to leave it out.
    let write: @Sendable (BrickLink.Lot, WriteContext) -> String?
    let read: @Sendable (inout LotDraft, String, ReadContext) -> Void

    init(_ name: String, _ column: BrickLink.LotField?, _ documents: BrickLinkDocuments,
         write: @escaping @Sendable (BrickLink.Lot, WriteContext) -> String? = { _, _ in nil },
         read: @escaping @Sendable (inout LotDraft, String, ReadContext) -> Void) {
        self.name = name
        self.column = column
        self.documents = documents
        self.write = write
        self.read = read
    }

    /// Leaves a value out at its default, except in a mass update, which sends what changed.
    static func unless(_ isDefault: Bool, _ context: WriteContext, _ text: @autoclosure () -> String) -> String? {
        isDefault && context.base == nil ? nil : text()
    }

    /// Lot texts are HTML on BrickLink's side; whether they travel entity-escaped depends on the document.
    static func lotText(_ text: String, escaped: Bool, _ context: WriteContext) -> String? {
        unless(text.isEmpty, context, escaped ? FieldText.htmlEscaped(text) : text)
    }

    static func tier(_ index: Int) -> [Self] {
        let columns: [BrickLink.LotField] = [.tierQ1, .tierQ2, .tierQ3]
        let priceColumns: [BrickLink.LotField] = [.tierP1, .tierP2, .tierP3]
        // All six or none: tiers go out together whenever one is used (or, in an update, changed).
        return [
            Self("TQ\(index + 1)", columns[index], [.inventory, .update],
                 write: { lot, context in lot.tierPrices.isUsed || context.base != nil ? String(lot.tierPrices[index].quantity) : nil },
                 read: { $0.lot.tierPrices[index].quantity = FieldText.integer($1, allowsGrouping: $2.allowsGrouping) ?? 0 }),
            Self("TP\(index + 1)", priceColumns[index], [.inventory, .update],
                 write: { lot, context in lot.tierPrices.isUsed || context.base != nil ? FieldText.amount(lot.tierPrices[index].price) : nil },
                 read: { $0.lot.tierPrices[index].price = FieldText.number($1, allowsGrouping: $2.allowsGrouping) ?? 0 }),
        ]
    }

    static let all: [Self] = [
        Self("ITEMTYPE", .itemType, [.inventory, .wanted, .request], write: { lot, _ in lot.itemTypeID.map(String.init) },
             read: { draft, text, _ in draft.reference { $0.itemTypeID = FieldText.itemType(text) } }),
        Self("ITEMID", .itemID, [.inventory, .wanted, .request], write: { lot, _ in lot.itemID },
             read: { draft, text, _ in draft.reference { $0.itemID = text.trimmingCharacters(in: .whitespaces) } }),
        Self("COLOR", .color, [.inventory, .wanted, .request], write: { lot, context in
            // Wanted lists name a color only for items that come in colors and when one is wanted.
            guard context.document == .wanted else { return String(lot.colorID) }
            return lot.colorChoice == .any || lot.itemType?.hasColors == false ? nil : String(lot.colorID)
        }, read: { draft, text, _ in
            draft.reference { $0.colorID = UInt32(text.trimmingCharacters(in: .whitespaces)) ?? BrickLink.Color.invalidID }
        }),
        Self("CATEGORY", .category, [.inventory], write: { lot, _ in lot.categoryID == 0 ? nil : String(lot.categoryID) },
             read: { draft, text, _ in draft.raw.categoryID = UInt32(text.trimmingCharacters(in: .whitespaces)) ?? BrickLink.Category.invalidID }),
        Self("CONDITION", .condition, [.inventory, .update, .wanted], write: { lot, _ in
            lot.condition == .any ? nil : FieldText.condition(lot.condition)
        }, read: { draft, text, _ in draft.lot.condition = FieldText.condition(text) ?? .new }),
        Self("SUBCONDITION", .condition, [.inventory, .update], write: { lot, _ in FieldText.subCondition(lot.subCondition, sealed: "S") },
             read: { draft, text, _ in draft.lot.subCondition = FieldText.subCondition(text) }),
        Self("QTY", .quantity, [.inventory, .update, .request], write: { lot, context in
            guard let base = context.base else { return String(lot.quantity) }
            let change = lot.quantity - base.quantity
            return change < 0 ? String(change) : "+\(change)" // updates add or subtract
        }, read: { draft, text, context in draft.lot.quantity = FieldText.integer(text, allowsGrouping: context.allowsGrouping) ?? 0 }),
        Self("MINQTY", .quantity, [.wanted], write: { lot, _ in lot.quantity > 0 ? String(lot.quantity) : nil },
             read: { draft, text, _ in draft.lot.quantity = FieldText.integer(text, allowsGrouping: true) ?? 0 }),
        Self("QTYFILLED", .have, [.wanted], write: { lot, _ in lot.have > 0 ? String(lot.have) : nil },
             read: { draft, text, _ in draft.lot.have = FieldText.integer(text, allowsGrouping: true) ?? 0 }),
        Self("BULK", .bulk, [.inventory, .update], write: { lot, context in unless(lot.bulkQuantity == 1, context, String(lot.bulkQuantity)) },
             read: { draft, text, context in draft.lot.bulkQuantity = FieldText.integer(text, allowsGrouping: context.allowsGrouping) ?? 1 }),
        Self("PRICE", .price, [.inventory, .update], write: { lot, _ in FieldText.amount(lot.price) },
             read: { draft, text, context in draft.lot.price = FieldText.number(text, allowsGrouping: context.allowsGrouping) ?? 0 }),
        Self("MAXPRICE", .price, [.wanted], write: { lot, _ in lot.price > 0 ? FieldText.amount(lot.price) : nil },
             read: { draft, text, _ in draft.lot.price = FieldText.number(text, allowsGrouping: true) ?? 0 }),
        Self("MYCOST", .cost, [.inventory, .update], write: { lot, context in unless(lot.cost == 0, context, FieldText.amount(lot.cost)) },
             read: { draft, text, context in draft.lot.cost = FieldText.number(text, allowsGrouping: context.allowsGrouping) ?? 0 }),
        Self("SALE", .sale, [.inventory, .update], write: { lot, context in unless(lot.sale == 0, context, String(lot.sale)) },
             read: { draft, text, _ in draft.lot.sale = FieldText.integer(text) ?? 0 }),
    ] + (0 ..< BrickLink.TierPrices.count).flatMap(tier) + [
        Self("LOTID", .lotID, [.inventory], read: { draft, text, _ in draft.lot.lotID = UInt32(text.trimmingCharacters(in: .whitespaces)) ?? 0 }),
        Self("RETAIN", .retain, [.inventory, .update], write: { lot, context in unless(!lot.retain, context, FieldText.yesNo(lot.retain)) },
             read: { draft, text, _ in draft.lot.retain = FieldText.flag(text) }),
        Self("STOCKROOM", .stockroom, [.inventory, .update], write: { lot, context in
            unless(lot.stockroom == .none, context, FieldText.yesNo(lot.stockroom != .none))
        }, read: { draft, text, _ in draft.isStockroom = FieldText.flag(text) }),
        Self("STOCKROOMID", .stockroom, [.inventory, .update], write: { lot, _ in FieldText.stockroom(lot.stockroom) },
             read: { draft, text, _ in draft.stockroomID = FieldText.stockroom(text) }),
        Self("BUYERUSERNAME", .reserved, [.inventory], write: { lot, context in unless(lot.reserved.isEmpty, context, lot.reserved) },
             read: { draft, text, _ in draft.lot.reserved = text }),
        Self("REMARKS", .remarks, [.inventory, .update, .wanted], write: { lot, context in
            lotText(lot.remarks, escaped: context.document == .wanted || context.workarounds.contains(.doubleEscapedRemarks), context)
        }, read: { draft, text, context in
            draft.lot.remarks = context.workarounds.contains(.doubleEscapedRemarks) ? FieldText.htmlUnescaped(text) : text
        }),
        Self("DESCRIPTION", .comments, [.inventory, .update], write: { lot, context in
            lotText(lot.comments, escaped: context.workarounds.contains(.doubleEscapedComments), context)
        }, read: { draft, text, context in
            draft.lot.comments = context.workarounds.contains(.doubleEscapedComments) ? FieldText.htmlUnescaped(text) : text
        }),
        Self("MYWEIGHT", .weight, [.inventory], write: { lot, _ in lot.hasCustomWeight ? FieldText.grams(lot.customWeight) : nil },
             read: { draft, text, context in draft.lot.customWeight = FieldText.number(text, allowsGrouping: context.allowsGrouping) ?? 0 }),
        Self("DATEADDED", .dateAdded, [.inventory], read: { draft, text, _ in draft.lot.dateAdded = ESTDate.parse(text) }),
        Self("DATELASTSOLD", .dateLastSold, [.inventory], read: { draft, text, _ in draft.lot.dateLastSold = ESTDate.parse(text) }),
        // An order's batch shows as the lot's marker.
        Self("ORDERBATCH", .marker, [.order], read: { draft, text, _ in draft.lot.markerText = text }),
        Self("EXTRA", .status, [.request], write: { lot, _ in lot.status == .extra ? "Y" : nil }, read: { _, _, _ in }),
        Self("WANTEDLISTID", nil, [.wanted], write: { _, context in context.wantedListID }, read: { _, _, _ in }),
    ]

    static func fields(in documents: BrickLinkDocuments) -> [String: Self] {
        Dictionary(all.filter { !$0.documents.isDisjoint(with: documents) }.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
    }

    static let wantedOnlyNames: Set<String> = Set(all.filter { $0.documents == .wanted }.map(\.name))
}

extension BrickLink.XMLWorkarounds {
    /// The catalog's record of BrickLink's quirks; all of them without a catalog.
    static func of(_ catalog: BrickLink.Catalog?) -> Self { catalog?.xmlWorkarounds ?? .all }
}

// MARK: - Reading

extension BrickLink {
    /// Reads BrickLink XML. Lots are resolved against `catalog` (if any); wanted lists may leave the color open.
    public static func importXML(_ data: Data, source: XMLSource = .plainOrWanted, catalog: Catalog?) throws -> XMLImport {
        let workarounds = XMLWorkarounds.of(catalog)
        var data = data
        if source == .order, workarounds.contains(.unescapedOrderText) { data = escapingBareAmpersands(data) }
        let root = try XMLReader.parse(data)

        let items: [XMLElementNode]
        switch (source, root.name) {
        case (.order, "ORDER"): items = root.elements.filter { $0.name == "ITEM" }
        case (.order, "ORDERS"): items = root.elements.filter { $0.name == "ORDER" }.flatMap { $0.elements.filter { $0.name == "ITEM" } }
        case (.order, _): throw InventoryFormatError.notBrickLinkXML(root: root.name, expected: "ORDER")
        case (_, "INVENTORY"): items = root.elements.filter { $0.name == "ITEM" }
        default: throw InventoryFormatError.notBrickLinkXML(root: root.name, expected: "INVENTORY")
        }

        let isWanted = switch source {
        case .wanted: true
        case .plainOrWanted: items.contains { $0.elements.contains { BrickLinkXMLField.wantedOnlyNames.contains($0.name) } }
        case .plain, .order, .store: false
        }
        let documents: BrickLinkDocuments = isWanted ? .wanted : source == .order ? [.inventory, .order] : .inventory
        let fields = BrickLinkXMLField.fields(in: documents)
        let context = BrickLinkXMLField.ReadContext(
            workarounds: workarounds, allowsGrouping: source == .order && workarounds.contains(.groupedOrderQuantities))

        var report = ParseReport()
        // The document's currency: the one `BASECURRENCYCODE` its items name (USD when none does).
        var currencyCode: String?
        for element in items.flatMap(\.elements) where element.name == "BASECURRENCYCODE" {
            let code = element.text.trimmingCharacters(in: .whitespaces)
            if code.isEmpty { continue }
            if let currencyCode, currencyCode != code { throw InventoryFormatError.multipleCurrencies }
            currencyCode = code
        }
        let lots = items.map { item in
            var draft = LotDraft()
            if isWanted { draft.lot.condition = .any } // a wanted list without a condition takes either
            for element in item.elements { fields[element.name]?.read(&draft, element.text, context) }
            var lot = draft.settled()
            if let catalog { report.count(catalog.resolve(&lot, allowsAnyColor: isWanted)) }
            return lot
        }

        let purpose: InventoryPurpose = switch source {
        case .store: .store
        case .order: .purchase
        case .wanted: .build
        case .plain, .plainOrWanted: lots.contains { $0.lotID != 0 } ? .store : isWanted ? .build : .collection
        }
        return XMLImport(lots: lots, currencyCode: currencyCode ?? "USD", report: report, purpose: purpose)
    }

    /// Order downloads can carry a raw `&` in text; escape any that doesn't start an entity.
    static func escapingBareAmpersands(_ data: Data) -> Data {
        let text = String(decoding: data, as: UTF8.self)
        guard text.contains("&") else { return data }
        let fixed = text.replacing(/&(?!(?:[A-Za-z]+|#[0-9]+|#x[0-9A-Fa-f]+);)/, with: "&amp;")
        return Data(fixed.utf8)
    }
}

/// BrickLink store times (`DATEADDED`, `DATELASTSOLD`): US-style, in New York time.
enum ESTDate {
    static let timeZone = TimeZone(identifier: "America/New_York")!

    /// `M/d/yyyy h:mm:ss AM` or a bare `M/d/yyyy` (midnight in New York).
    static func parse(_ text: String) -> Date? {
        let pattern = /^\s*(\d{1,2})\/(\d{1,2})\/(\d{4})(?:\s+(\d{1,2}):(\d{2})(?::(\d{2}))?\s*([AaPp][Mm])?)?\s*$/
        guard let match = text.wholeMatch(of: pattern),
              let month = Int(match.1), let day = Int(match.2), let year = Int(match.3) else { return nil }
        var hour = match.4.flatMap { Int($0) } ?? 0
        if let meridiem = match.7?.uppercased() {
            guard (1 ... 12).contains(hour) else { return nil }
            hour = hour % 12 + (meridiem == "PM" ? 12 : 0)
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = DateComponents(year: year, month: month, day: day, hour: hour,
                                        minute: match.5.flatMap { Int($0) } ?? 0, second: match.6.flatMap { Int($0) } ?? 0)
        guard let date = calendar.date(from: components) else { return nil }
        // Reject overflowing dates (13/40) rather than rolling them over.
        let check = calendar.dateComponents([.year, .month, .day], from: date)
        guard check.year == year, check.month == month, check.day == day else { return nil }
        return date
    }
}

// MARK: - Writing

extension Collection<BrickLink.Lot> {
    /// A mass upload file: lots that can be listed (included or extra, resolved to a specific color and condition).
    public func brickLinkXML(catalog: BrickLink.Catalog?) -> String {
        BrickLink.inventoryXML(brickLinkXMLItems(catalog: catalog))
    }

    /// The upload's `ITEM` elements, for callers that split uploads under BrickLink's size limit.
    public func brickLinkXMLItems(catalog: BrickLink.Catalog?) -> [String] {
        let context = BrickLinkXMLField.WriteContext(document: .inventory, workarounds: .of(catalog))
        return filter { $0.status != .exclude && $0.reference.isResolved && $0.colorChoice != .any && $0.condition != .any }
            .map { BrickLink.itemXML($0, context: context) }
    }

    /// A wanted list upload: `quantity` wanted, `have` filled, `price` as the most to pay.
    public func wantedListXML(wantedListID: String? = nil) -> String {
        BrickLink.inventoryXML(wantedListXMLItems(wantedListID: wantedListID))
    }

    public func wantedListXMLItems(wantedListID: String? = nil) -> [String] {
        let context = BrickLinkXMLField.WriteContext(document: .wanted, workarounds: .all, wantedListID: wantedListID)
        return filter { $0.status != .exclude && $0.reference.isResolved }.map { BrickLink.itemXML($0, context: context) }
    }

    /// An inventory request: the items, colors and quantities, extras marked.
    public func inventoryRequestXML() -> String {
        let context = BrickLinkXMLField.WriteContext(document: .request, workarounds: .all)
        return BrickLink.inventoryXML(filter { $0.status != .exclude && $0.reference.isResolved && $0.colorChoice != .any }
            .map { BrickLink.itemXML($0, context: context) })
    }
}

extension BrickLink.Inventory {
    /// A mass update file for the store lots changed or removed since the difference base.
    public func brickLinkUpdateXML(catalog: BrickLink.Catalog?) -> String {
        BrickLink.inventoryXML(brickLinkUpdateXMLItems(catalog: catalog))
    }

    /// One `ITEM` per changed store lot: the elements of the columns `Row.isChanged(_:)` reports (all six tier
    /// elements when any tier changed), quantity as a signed change. Lots that went to zero or below, and removed
    /// lots, are deleted. Items and colors can't change through an update; lots without a lot id need an upload.
    public func brickLinkUpdateXMLItems(catalog: BrickLink.Catalog?) -> [String] {
        let workarounds = BrickLink.XMLWorkarounds.of(catalog)
        let tiers: Set<BrickLink.LotField> = [.tierQ1, .tierP1, .tierQ2, .tierP2, .tierQ3, .tierP3]
        let updates = rows().compactMap { row -> String? in
            guard row.lot.lotID != 0, let base = row.base else { return nil }
            // An update can't take a lot to zero (BrickLink rejects it), so a sold-out lot is deleted unless retained.
            guard row.lot.quantity > 0 || row.lot.retain else { return base.quantity > 0 ? Self.deletion(row.lot.lotID) : nil }
            var changed = Set(BrickLink.LotField.storeFields.filter(row.isChanged))
            if !changed.isDisjoint(with: tiers) { changed.formUnion(tiers) }
            let context = BrickLinkXMLField.WriteContext(document: .update, workarounds: workarounds, base: base)
            var xml = XMLWriter()
            var wroteChange = false
            xml.startElement("ITEM")
            xml.textElement("LOTID", String(row.lot.lotID))
            for field in BrickLinkXMLField.all where field.documents.contains(.update) {
                guard let column = field.column, changed.contains(column), let text = field.write(row.lot, context) else { continue }
                xml.textElement(field.name, text)
                wroteChange = true
            }
            xml.endElement()
            return wroteChange ? xml.output : nil
        }
        return updates + removedStoreLots.map { Self.deletion($0.lotID) }
    }

    /// Store lots whose lots were removed since the difference base, by lot id.
    public var removedStoreLots: [BrickLink.Lot] {
        let present = Set(lots.map(\.id))
        return differenceBase.values.filter { $0.lotID != 0 && !present.contains($0.id) }.sorted { $0.lotID < $1.lotID }
    }

    private static func deletion(_ lotID: UInt32) -> String {
        var xml = XMLWriter()
        xml.startElement("ITEM")
        xml.textElement("LOTID", String(lotID))
        xml.textElement("DELETE", "Y")
        xml.endElement()
        return xml.output
    }
}

extension BrickLink {
    /// Wraps `ITEM` elements in an `INVENTORY` document (BrickLink uploads take no XML declaration).
    public static func inventoryXML(_ items: some Collection<String>) -> String {
        "<INVENTORY>" + items.joined() + "</INVENTORY>"
    }

    static func itemXML(_ lot: Lot, context: BrickLinkXMLField.WriteContext) -> String {
        var xml = XMLWriter()
        xml.startElement("ITEM")
        for field in BrickLinkXMLField.all where field.documents.contains(context.document) {
            if let text = field.write(lot, context) { xml.textElement(field.name, text) }
        }
        xml.endElement()
        return xml.output
    }
}
