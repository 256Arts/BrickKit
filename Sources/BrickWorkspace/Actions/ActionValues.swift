import Foundation

// The values `WorkspaceActions` takes and returns. They're plain `Codable` values, so App Intents wrap them in
// entities and the MCP server sends them to assistants as JSON.

// MARK: - Inventories

/// An inventory the app can show, without its lots.
public struct InventorySummary: Identifiable, Hashable, Sendable, Codable {
    public enum Kind: String, Hashable, Sendable, Codable {
        /// A file in the library.
        case library
        /// A file outside the library, opened in place.
        case recent
        /// A working copy of something in the BrickLink account.
        case brickLink
    }

    /// `InventoryID.description`, e.g. `library:Parts.bsx`.
    public var id: String
    public var kind: Kind
    public var title: String
    /// Lot count, item count and currency are known once the inventory has been opened.
    public var lots: Int?
    public var items: Int?
    public var currencyCode: String?
    public var purpose: String?

    @MainActor public init(id: InventoryID, title: String, document: InventoryDocument? = nil) {
        self.id = id.description
        switch id {
        case .library: kind = .library
        case .recent: kind = .recent
        case .brickLink: kind = .brickLink
        }
        self.title = title
        if let document, document.state == .ready {
            let inventory = document.inventory
            lots = inventory.lots.count
            items = inventory.lots.reduce(0) { $0 + ($1.status == .exclude ? 0 : $1.quantity) }
            currencyCode = inventory.currencyCode
            purpose = inventory.purpose.rawValue
        }
    }

    public var inventoryID: InventoryID? { InventoryID(id) }
}

/// One lot as actions report it. `index` is its position in the inventory, which edits and removals take.
public struct LotRecord: Hashable, Sendable, Codable {
    public var index: Int
    public var itemType: String?
    public var itemID: String
    public var itemName: String
    /// `nil` for lots of any color (wanted lists).
    public var colorID: UInt32?
    public var colorName: String?
    /// `new`, `used` or `any`.
    public var condition: String
    /// `complete`, `incomplete` or `sealed` (sets only).
    public var completeness: String?
    /// `include`, `exclude` or `extra`.
    public var status: String
    public var quantity: Int
    public var have: Int?
    public var price: Double
    public var cost: Double?
    public var sale: Int?
    public var bulk: Int?
    public var tierPrices: [TierPrice]?
    public var remarks: String?
    public var comments: String?
    public var reserved: String?
    public var retain: Bool?
    public var stockroom: String?
    public var lotID: UInt32?
    /// The item isn't in the catalog (or the catalog isn't loaded): its ids are kept as the file had them.
    public var incomplete: Bool?
    /// Changed since the inventory was downloaded or its differences were reset.
    public var changed: Bool?

    public struct TierPrice: Hashable, Sendable, Codable {
        public var quantity: Int
        public var price: Double
    }

    public init(_ row: BrickLink.Inventory.Row) {
        let lot = row.lot
        index = row.index
        itemType = lot.itemTypeID.map(String.init)
        itemID = lot.itemID
        itemName = lot.itemName
        if lot.colorChoice == .any {
            colorID = nil
            colorName = String(localized: "Any Color")
        } else {
            colorID = lot.colorID == BrickLink.Color.invalidID ? nil : lot.colorID
            colorName = lot.colorName.isEmpty ? nil : lot.colorName
        }
        condition = ConditionName(lot.condition).rawValue
        completeness = lot.subCondition == .none ? nil : lot.subCondition.rawValue
        status = lot.status.rawValue
        quantity = lot.quantity
        have = lot.have == 0 ? nil : lot.have
        price = lot.price
        cost = lot.cost == 0 ? nil : lot.cost
        sale = lot.sale == 0 ? nil : lot.sale
        bulk = lot.bulkQuantity == 1 ? nil : lot.bulkQuantity
        tierPrices = lot.tierPrices.isUsed ? lot.tierPrices.map { TierPrice(quantity: $0.quantity, price: $0.price) } : nil
        remarks = lot.remarks.isEmpty ? nil : lot.remarks
        comments = lot.comments.isEmpty ? nil : lot.comments
        reserved = lot.reserved.isEmpty ? nil : lot.reserved
        retain = lot.retain ? true : nil
        stockroom = lot.stockroom == .none ? nil : lot.stockroom.rawValue
        lotID = lot.lotID == 0 ? nil : lot.lotID
        incomplete = lot.isIncomplete ? true : nil
        changed = row.isChanged ? true : nil
    }
}

/// A page of an inventory's lots.
public struct LotPage: Hashable, Sendable, Codable {
    public var inventory: InventorySummary
    /// Lots matching the filter (all lots without one).
    public var matchingLots: Int
    public var offset: Int
    public var lots: [LotRecord]
    /// The offset of the next page; `nil` on the last one.
    public var nextOffset: Int?
}

/// What an edit did to an inventory.
public struct EditResult: Hashable, Sendable, Codable {
    public var inventory: InventorySummary
    /// Lots changed, added or removed.
    public var changedLots: Int
    /// The lots added or changed, as they are now.
    public var lots: [LotRecord]
    /// The name of the undo step ("Add Lots"), empty when nothing changed.
    public var undoName: String
}

/// A new inventory made from a file.
public struct ImportResult: Hashable, Sendable, Codable {
    public var inventory: InventorySummary
    public var lots: Int
    /// Lots whose item or color isn't in the catalog. They're kept, marked incomplete.
    public var incompleteLots: Int
    /// Lots whose item or color the catalog's change log renamed.
    public var correctedLots: Int
}

/// A BrickLink mass upload file.
public struct BrickLinkXMLExport: Hashable, Sendable, Codable {
    public var xml: String
    /// Lots in the file.
    public var lots: Int
    /// Lots left out: excluded, incomplete, or without a specific color or condition.
    public var skippedLots: Int
}

// MARK: - Lot values

/// An item by BrickLink type letter and id (`P` + `3001`). Without a type, every type is tried in catalog order.
public struct ItemReference: Hashable, Sendable, Codable {
    public var id: String
    /// The type letter (`P`, `S`, `M`…) or name ("Part").
    public var itemType: String?

    public init(id: String, itemType: String? = nil) {
        self.id = id
        self.itemType = itemType
    }

    /// Parses `P3001`-style ids (type letter first) when `text` names an item that way, else takes it as a plain id.
    public init(typeAndID text: String) {
        if let first = text.first, first.isUppercase, first.isLetter, text.count > 1 {
            self.init(id: String(text.dropFirst()), itemType: String(first))
        } else {
            self.init(id: text)
        }
    }
}

/// A color by BrickLink id or by name (case doesn't matter).
public enum ColorReference: Hashable, Sendable, Codable {
    case id(UInt32)
    case name(String)

    /// Accepts a number (an id) or a string (a name, or digits for an id).
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let id = try? container.decode(UInt32.self) {
            self = .id(id)
        } else {
            let text = try container.decode(String.self).trimmingCharacters(in: .whitespaces)
            self = UInt32(text).map(ColorReference.id) ?? .name(text)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .id(id): try container.encode(id)
        case let .name(name): try container.encode(name)
        }
    }

    var text: String {
        switch self {
        case let .id(id): String(id)
        case let .name(name): name
        }
    }
}

/// A lot condition as text: `new`, `used` or (wanted lists) `any`.
enum ConditionName: String, Codable {
    case new, used, any

    init(_ condition: BrickLink.Condition) {
        switch condition {
        case .new: self = .new
        case .used: self = .used
        case .any: self = .any
        }
    }

    var condition: BrickLink.Condition {
        switch self {
        case .new: .new
        case .used: .used
        case .any: .any
        }
    }
}

/// Values to give a lot. Every value is optional: what's left out stays as it is (or the default, for a new lot).
public struct LotChanges: Hashable, Sendable {
    /// A different item (edits only; a new lot names its item in `NewLot`).
    public var item: ItemReference?
    public var color: ColorReference?
    public var condition: BrickLink.Condition?
    public var completeness: BrickLink.SubCondition?
    public var status: BrickLink.Status?
    public var quantity: Int?
    public var have: Int?
    /// In the inventory's currency.
    public var price: Double?
    public var cost: Double?
    /// Percent off, 0–99.
    public var sale: Int?
    public var bulk: Int?
    public var remarks: String?
    public var comments: String?
    public var reserved: String?
    public var retain: Bool?
    public var stockroom: BrickLink.Stockroom?
    /// Changes relative to each lot's own value ("+10%" on the price), applied after the values above.
    public var adjustments: [Adjustment]

    /// A number field changed by an operation.
    public struct Adjustment: Hashable, Sendable {
        public var field: BrickLink.LotField
        public var operation: BrickLink.NumericOperation

        public init(field: BrickLink.LotField, operation: BrickLink.NumericOperation) {
            self.field = field
            self.operation = operation
        }
    }

    public init(item: ItemReference? = nil, color: ColorReference? = nil, condition: BrickLink.Condition? = nil,
                completeness: BrickLink.SubCondition? = nil, status: BrickLink.Status? = nil, quantity: Int? = nil,
                have: Int? = nil, price: Double? = nil, cost: Double? = nil, sale: Int? = nil, bulk: Int? = nil,
                remarks: String? = nil, comments: String? = nil, reserved: String? = nil, retain: Bool? = nil,
                stockroom: BrickLink.Stockroom? = nil, adjustments: [Adjustment] = []) {
        self.item = item
        self.color = color
        self.condition = condition
        self.completeness = completeness
        self.status = status
        self.quantity = quantity
        self.have = have
        self.price = price
        self.cost = cost
        self.sale = sale
        self.bulk = bulk
        self.remarks = remarks
        self.comments = comments
        self.reserved = reserved
        self.retain = retain
        self.stockroom = stockroom
        self.adjustments = adjustments
    }

    /// Whether nothing would change.
    public var isEmpty: Bool { self == LotChanges() }

    /// Number fields set to a value.
    var numbers: [(BrickLink.LotField, Double)] {
        [(.quantity, quantity.map(Double.init)), (.have, have.map(Double.init)), (.price, price), (.cost, cost),
         (.sale, sale.map(Double.init)), (.bulk, bulk.map(Double.init))]
            .compactMap { field, value in value.map { (field, $0) } }
    }

    /// Text fields set to a value.
    var texts: [(BrickLink.LotField, String)] {
        [(.remarks, remarks), (.comments, comments), (.reserved, reserved)]
            .compactMap { field, value in value.map { (field, $0) } }
    }
}

/// A lot to add: an item and its values. The quantity defaults to 1, the color to the item's default.
public struct NewLot: Hashable, Sendable {
    public var item: ItemReference
    public var values: LotChanges

    public init(item: ItemReference, values: LotChanges = LotChanges()) {
        self.item = item
        self.values = values
    }
}

// MARK: - Catalog

/// A catalog item as actions report it.
public struct CatalogItem: Hashable, Sendable, Codable {
    /// The type letter and id, e.g. `P3001`: what `catalogItems(_:)` takes.
    public var itemTypeAndID: String
    public var id: String
    public var name: String
    /// The type letter: `P`, `S`, `M`…
    public var itemType: String
    public var typeName: String
    public var category: String?
    public var categoryID: UInt32?
    public var yearReleased: Int?
    public var yearLastProduced: Int?
    /// Grams.
    public var weight: Double?
    /// Whether the catalog lists its parts (it can be parted out).
    public var hasPartInventory: Bool
    /// For items found by a part color code: the color the code stands for.
    public var colorID: UInt32?
    public var colorName: String?

    public init(_ item: BrickLink.Item, color: BrickLink.Color? = nil) {
        itemTypeAndID = item.itemTypeAndID
        id = item.id
        name = item.name
        itemType = item.itemTypeID.map(String.init) ?? ""
        typeName = item.itemType?.name ?? ""
        category = item.category?.name
        categoryID = item.category?.id
        yearReleased = item.yearReleased
        yearLastProduced = item.yearLastProduced == item.yearReleased ? nil : item.yearLastProduced
        weight = item.weight > 0 ? item.weight : nil
        hasPartInventory = item.hasInventory
        colorID = color?.id
        colorName = color?.name
    }
}

/// A catalog search. Text works as in the app's catalog browser: id or name words, `"phrases"`, `-excluded`
/// words, part color codes (element ids), and `id:`, `name:`, `year:` fields.
public struct CatalogQuery: Hashable, Sendable, Codable {
    public static let maximumLimit = 500

    public var text: String
    /// The type letter (`P`, `S`, `M`…) or name.
    public var itemType: String?
    public var categoryID: UInt32?
    /// Only items known in this color.
    public var color: ColorReference?
    public var minYear: Int?
    public var maxYear: Int?
    /// Only items whose parts are listed (sets, most minifigures…).
    public var requiresPartInventory: Bool
    /// At most this many items, capped at `maximumLimit`.
    public var limit: Int

    public init(text: String = "", itemType: String? = nil, categoryID: UInt32? = nil, color: ColorReference? = nil,
                minYear: Int? = nil, maxYear: Int? = nil, requiresPartInventory: Bool = false, limit: Int = 50) {
        self.text = text
        self.itemType = itemType
        self.categoryID = categoryID
        self.color = color
        self.minYear = minYear
        self.maxYear = maxYear
        self.requiresPartInventory = requiresPartInventory
        self.limit = limit
    }
}

public struct CatalogQueryResult: Hashable, Sendable, Codable {
    public var items: [CatalogItem]
    /// Every match, including those past the limit.
    public var matchingItems: Int
}

/// The catalog's vocabulary: item types, categories, colors and relationships, by id.
public struct CatalogSchema: Hashable, Sendable, Codable {
    public struct ItemType: Hashable, Sendable, Codable {
        public var id: String
        public var name: String
        public var hasColors: Bool
        public var hasPartInventories: Bool
        public var categoryIDs: [UInt32]
    }

    public struct Category: Hashable, Sendable, Codable {
        public var id: UInt32
        public var name: String
    }

    public struct Color: Hashable, Sendable, Codable {
        public var id: UInt32
        public var name: String
        /// `#RRGGBB`.
        public var rgb: String?
        /// Solid, transparent, chrome, metallic, pearl, satin, milky, glitter, speckle, modulex.
        public var types: [String]
    }

    public struct Relationship: Hashable, Sendable, Codable {
        public var id: UInt32
        public var name: String
        public var count: UInt32
    }

    public var generated: Date
    public var items: Int
    public var itemTypes: [ItemType]
    public var categories: [Category]?
    public var colors: [Color]?
    public var relationships: [Relationship]?
}

/// One price guide to fetch.
public struct PriceGuideRequest: Hashable, Sendable, Codable {
    public var item: ItemReference
    /// Needed for items that come in colors.
    public var color: ColorReference?

    public init(item: ItemReference, color: ColorReference? = nil) {
        self.item = item
        self.color = color
    }
}

/// A fetched price guide (prices in US dollars), or why there's none.
public struct PriceGuideResult: Hashable, Sendable, Codable {
    public var item: ItemReference
    public var itemName: String?
    public var colorID: UInt32?
    public var colorName: String?
    /// Recent sales and current listings, new and used: `priceGuide[.recentSales, .new].average`.
    public var priceGuide: BrickLink.PriceGuide.Data?
    public var lastUpdated: Date?
    public var error: String?
}
