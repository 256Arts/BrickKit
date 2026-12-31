import BrickCore
import Foundation

// `.bsx` inventory files. One table (`BSXField.all`) says, per lot element, what it holds; the reader and
// the writer both walk it. Element order, which elements are left out at their defaults, and the number
// formats are fixed by the format, so files written here match other `.bsx` writers byte for byte.

/// One element of an `<Item>`: how a lot spells it and reads it back. The same values, always spelled out,
/// form the `<DifferenceBaseValues>` attributes that record the lot's difference base.
struct BSXField: Sendable {
    enum Content {
        case text(String)
        /// An empty element, e.g. `<Retain/>`.
        case flag
    }

    let name: String
    /// The element, or `nil` to leave it out.
    let element: @Sendable (BrickLink.Lot) -> Content?
    /// The value as a difference-base attribute; `nil` for elements that aren't part of the base
    /// (catalog names, markers, dates).
    let baseValue: (@Sendable (BrickLink.Lot) -> String)?
    let read: @Sendable (inout LotDraft, String) -> Void

    /// A field whose element is the attribute value, left out at `omitted`.
    static func value(_ name: String, omittedWhen omitted: @escaping @Sendable (BrickLink.Lot) -> Bool = { _ in false },
                      _ value: @escaping @Sendable (BrickLink.Lot) -> String,
                      read: @escaping @Sendable (inout LotDraft, String) -> Void) -> Self {
        Self(name: name, element: { omitted($0) ? nil : .text(value($0)) }, baseValue: value, read: read)
    }

    /// A catalog name: always written, never part of the base.
    static func name(_ name: String, _ value: @escaping @Sendable (BrickLink.Lot) -> String,
                     read: @escaping @Sendable (inout LotDraft, String) -> Void) -> Self {
        Self(name: name, element: { .text(value($0)) }, baseValue: nil, read: read)
    }

    /// Bookkeeping that isn't part of the base, written only when set.
    static func note(_ name: String, _ value: @escaping @Sendable (BrickLink.Lot) -> String?,
                     read: @escaping @Sendable (inout LotDraft, String) -> Void) -> Self {
        Self(name: name, element: { value($0).map(Content.text) }, baseValue: nil, read: read)
    }

    static func tier(_ index: Int) -> [Self] {
        [
            .value("TQ\(index + 1)", omittedWhen: { $0.tierPrices[index].quantity == 0 }, { String($0.tierPrices[index].quantity) },
                   read: { $0.lot.tierPrices[index].quantity = FieldText.integer($1) ?? 0 }),
            .value("TP\(index + 1)", omittedWhen: { $0.tierPrices[index].price == 0 }, { FieldText.amount($0.tierPrices[index].price) },
                   read: { $0.lot.tierPrices[index].price = FieldText.number($1) ?? 0 }),
        ]
    }

    static let all: [Self] = [
        .value("SourceCatalog", omittedWhen: { $0.reference.raw.sourceCatalog == nil }, { $0.reference.raw.sourceCatalog ?? "" },
               read: { draft, text in draft.reference { $0.sourceCatalog = text.isEmpty ? nil : text } }),
        .value("ItemID", { $0.itemID }, read: { draft, text in draft.reference { $0.itemID = text } }),
        .value("ItemTypeID", { $0.itemTypeID.map(String.init) ?? "" }, read: { draft, text in draft.reference { $0.itemTypeID = FieldText.itemType(text) } }),
        .value("ColorID", { String($0.colorID) }, read: { draft, text in
            draft.reference { $0.colorID = UInt32(text.trimmingCharacters(in: .whitespaces)) ?? BrickLink.Color.invalidID }
        }),
        .name("ItemName", { $0.itemName }, read: { $0.raw.itemName = $1 }),
        .name("ItemTypeName", { $0.itemTypeName }, read: { $0.raw.itemTypeName = $1 }),
        .name("ColorName", { $0.colorName }, read: { $0.raw.colorName = $1 }),
        .name("CategoryID", { String($0.categoryID) }, read: {
            $0.raw.categoryID = UInt32($1.trimmingCharacters(in: .whitespaces)) ?? BrickLink.Category.invalidID
        }),
        .name("CategoryName", { $0.categoryName }, read: { $0.raw.categoryName = $1 }),
        .value("Status", { lot in
            switch lot.status {
            case .include: "I"
            case .exclude: "X"
            case .extra: "E"
            }
        }, read: { draft, text in
            switch text.trimmingCharacters(in: .whitespaces).uppercased() {
            case "X": draft.lot.status = .exclude
            case "E": draft.lot.status = .extra
            default: draft.lot.status = .include
            }
        }),
        .value("Qty", { String($0.quantity) }, read: { $0.lot.quantity = FieldText.integer($1) ?? 0 }),
        .value("Have", omittedWhen: { $0.have == 0 }, { String($0.have) }, read: { $0.lot.have = FieldText.integer($1) ?? 0 }),
        .value("Price", { FieldText.amount($0.price) }, read: { $0.lot.price = FieldText.number($1) ?? 0 }),
        .value("Condition", { FieldText.condition($0.condition) }, read: { $0.lot.condition = FieldText.condition($1) ?? .new }),
        .value("SubCondition", omittedWhen: { $0.subCondition == .none }, { FieldText.subCondition($0.subCondition, sealed: "M") ?? "N" },
               read: { $0.lot.subCondition = FieldText.subCondition($1) }),
        .value("Bulk", omittedWhen: { $0.bulkQuantity == 1 }, { String($0.bulkQuantity) }, read: { $0.lot.bulkQuantity = FieldText.integer($1) ?? 1 }),
        .value("Sale", omittedWhen: { $0.sale == 0 }, { String($0.sale) }, read: { $0.lot.sale = FieldText.integer($1) ?? 0 }),
        .value("Cost", omittedWhen: { $0.cost == 0 }, { FieldText.amount($0.cost) }, read: { $0.lot.cost = FieldText.number($1) ?? 0 }),
        .value("Comments", omittedWhen: { $0.comments.isEmpty }, { $0.comments }, read: { $0.lot.comments = $1 }),
        .value("Remarks", omittedWhen: { $0.remarks.isEmpty }, { $0.remarks }, read: { $0.lot.remarks = $1 }),
        .value("Reserved", omittedWhen: { $0.reserved.isEmpty }, { $0.reserved }, read: { $0.lot.reserved = $1 }),
        .value("LotID", omittedWhen: { $0.lotID == 0 }, { String($0.lotID) }, read: {
            $0.lot.lotID = UInt32($1.trimmingCharacters(in: .whitespaces)) ?? 0
        }),
    ] + (0 ..< BrickLink.TierPrices.count).flatMap(tier) + [
        Self(name: "Retain", element: { $0.retain ? .flag : nil }, baseValue: { FieldText.yesNo($0.retain) },
             read: { $0.lot.retain = FieldText.flag($1) }),
        .value("Stockroom", omittedWhen: { $0.stockroom == .none }, { FieldText.stockroom($0.stockroom) ?? "N" }, read: { draft, text in
            let id = FieldText.stockroom(text)
            (draft.isStockroom, draft.stockroomID) = (id != nil || text.trimmingCharacters(in: .whitespaces).isEmpty, id)
        }),
        // Grams for the whole lot; only lots with their own weight store it (others use the catalog's).
        .value("TotalWeight", omittedWhen: { !$0.hasCustomWeight }, { FieldText.grams($0.totalWeight) },
               read: { $0.totalWeight = FieldText.number($1) }),
        .note("MarkerText", { $0.markerText.isEmpty ? nil : $0.markerText }, read: { $0.lot.markerText = $1 }),
        .note("MarkerColor", { $0.markerColor?.hexString() }, read: { $0.lot.markerColor = .init(hexString: $1) }),
        .note("DateAdded", { $0.dateAdded.map(FieldText.isoDate) }, read: { $0.lot.dateAdded = FieldText.isoDate($1) }),
        .note("DateLastSold", { $0.dateLastSold.map(FieldText.isoDate) }, read: { $0.lot.dateLastSold = FieldText.isoDate($1) }),
    ]

    static let byName: [String: Self] = Dictionary(all.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })

    /// Difference-base attributes: the base's values where they're spelled differently from the lot's.
    /// The weight only counts for lots that carry their own.
    static func baseAttributes(of lot: BrickLink.Lot, base: BrickLink.Lot) -> [(name: String, value: String)] {
        all.compactMap { field in
            guard let value = field.baseValue, field.name != "TotalWeight" || lot.hasCustomWeight else { return nil }
            let old = value(base)
            return old == value(lot) ? nil : (field.name, old)
        }
    }
}

// MARK: - Reading

extension BrickLink.Inventory {
    static let bsxRootNames: Set<String> = ["BrickStoreXML", "BrickStockXML"]

    public init(bsx data: Data, catalog: BrickLink.Catalog?, creationDate: Date? = nil) throws {
        var report = BrickLink.ParseReport()
        try self.init(bsx: data, catalog: catalog, creationDate: creationDate, report: &report)
    }

    /// Reads a `.bsx` document. `creationDate` (when the file was saved) decides which catalog renumberings
    /// apply to files that don't record a changelog id.
    public init(bsx data: Data, catalog: BrickLink.Catalog?, creationDate: Date? = nil, report: inout BrickLink.ParseReport) throws {
        let root = try XMLReader.parse(data)
        guard Self.bsxRootNames.contains(root.name) else { throw BrickLink.InventoryFormatError.notBrickStoreXML(root: root.name) }
        guard let inventory = root.elements.first(where: { $0.name == "Inventory" }) else {
            throw BrickLink.InventoryFormatError.missingInventory
        }
        let currency = inventory[attribute: "Currency"]?.trimmingCharacters(in: .whitespaces) ?? ""
        let changelogID = inventory[attribute: "BrickLinkChangelogId"].flatMap { UInt32($0.trimmingCharacters(in: .whitespaces)) } ?? 0
        let purpose = inventory[attribute: "Purpose"].flatMap(BrickLink.InventoryPurpose.init(rawValue:))
        let snapshot = BrickLink.ChangelogSnapshot(changelogID: changelogID, date: creationDate)

        var lots: [BrickLink.Lot] = []
        var bases: [BrickLink.Lot.ID: BrickLink.Lot] = [:]
        for element in inventory.elements where element.name == "Item" {
            var (lot, base, baseNamesReference) = Self.readBSXItem(element)
            if let catalog {
                // "Any color" is written as color 0 without a name.
                let raw = lot.reference.raw
                let allowsAnyColor = purpose == .build || lot.condition == .any || (raw.colorID == 0 && raw.colorName.isEmpty)
                report.count(catalog.resolve(&lot, asOf: snapshot, allowsAnyColor: allowsAnyColor))
                if baseNamesReference {
                    catalog.resolve(&base, asOf: snapshot, allowsAnyColor: allowsAnyColor)
                } else {
                    base.reference = lot.reference
                }
            }
            lots.append(lot)
            bases[lot.id] = base
        }

        self.init(lots: lots, currencyCode: currency.isEmpty ? "USD" : currency)
        isLegacyCurrency = currency.isEmpty
        differenceBase = bases
        recordedPurpose = purpose
        guiState = root.elements.filter { $0.name == "GuiState" }
    }

    public init(contentsOfBSX url: URL, catalog: BrickLink.Catalog?, report: inout BrickLink.ParseReport) throws {
        let data = try Data(contentsOf: url)
        let saved = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        try self.init(bsx: data, catalog: catalog, creationDate: saved, report: &report)
        fileURL = url
    }

    /// A lot and its difference base. The base starts as the lot and takes the `DifferenceBaseValues`
    /// attributes (or, in old files, `OrigQty`/`OrigPrice` elements).
    static func readBSXItem(_ element: BrickLink.XMLElementNode) -> (lot: BrickLink.Lot, base: BrickLink.Lot, baseNamesReference: Bool) {
        var draft = LotDraft()
        var baseValues: [(name: String, value: String)] = []
        for child in element.elements {
            switch child.name {
            case "DifferenceBaseValues": baseValues += child.attributes
            case "OrigQty": baseValues.append(("Qty", child.text))
            case "OrigPrice": baseValues.append(("Price", child.text))
            default: BSXField.byName[child.name]?.read(&draft, child.text)
            }
        }
        let lot = draft.settled()
        var baseDraft = LotDraft(lot: lot, raw: draft.raw)
        for (name, value) in baseValues { BSXField.byName[name]?.read(&baseDraft, value) }
        return (lot, baseDraft.settled(), baseDraft.namesReference)
    }
}

// MARK: - Writing

extension BrickLink.Inventory {
    /// The inventory as a `.bsx` document. `changelogID` is the newest catalog changelog entry the lots were
    /// resolved against (0 if unknown).
    public func bsxData(changelogID: UInt32) -> Data {
        var xml = XMLWriter(indent: 1)
        xml.startDocument()
        xml.startElement("BrickStoreXML")

        var attributes = [(name: "Currency", value: isLegacyCurrency ? "USD" : currencyCode)]
        if changelogID != 0 { attributes.append(("BrickLinkChangelogId", String(changelogID))) }
        if let recordedPurpose { attributes.append(("Purpose", recordedPurpose.rawValue)) }
        xml.startElement("Inventory", attributes: attributes)
        for lot in lots {
            xml.startElement("Item")
            for field in BSXField.all {
                switch field.element(lot) {
                case let .text(text)?: xml.textElement(field.name, text)
                case .flag?: xml.emptyElement(field.name)
                case nil: break
                }
            }
            if let base = differenceBase[lot.id] {
                let changed = BSXField.baseAttributes(of: lot, base: base)
                if !changed.isEmpty { xml.emptyElement("DifferenceBaseValues", attributes: changed) }
            }
            xml.endElement()
        }
        xml.endElement()

        if guiState.isEmpty {
            // What a file without view state carries, so other readers find the element they expect.
            xml.emptyElement("GuiState", attributes: [("Application", "BrickKit"), ("Version", "2")])
        } else {
            for state in guiState { xml.write(state) }
        }
        xml.endDocument()
        return Data(xml.output.utf8)
    }

    /// Saves atomically and remembers `url` as the inventory's file.
    public mutating func writeBSX(to url: URL, changelogID: UInt32) throws {
        try bsxData(changelogID: changelogID).write(to: url, options: .atomic)
        fileURL = url
    }
}
