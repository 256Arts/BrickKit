import BrickCore
import Foundation

extension BrickLink {
    public enum SubCondition: Hashable, Sendable, CaseIterable {
        case none, complete, incomplete, sealed
    }

    public enum Stockroom: Hashable, Sendable, CaseIterable {
        case none, a, b, c
    }

    /// Whether a lot counts towards the inventory (`exclude` lots are skipped by every export).
    public enum Status: Hashable, Sendable, CaseIterable {
        case include, exclude, extra
    }

    /// One price break: buyers of at least `quantity` pay `price` per unit.
    public struct TierPrice: Hashable, Sendable {
        public var quantity: Int
        public var price: Double
        public init(quantity: Int = 0, price: Double = 0) {
            self.quantity = quantity
            self.price = price
        }
    }

    /// The raw item/color references of a lot that could not be resolved against the catalog.
    /// Kept as-is so unknown items survive a load/save cycle.
    public struct Incomplete: Hashable, Sendable {
        public var itemID = ""
        /// `nil` = the file named no known item type.
        public var itemTypeID: Character?
        public var categoryID = Category.invalidID
        public var colorID = Color.invalidID
        public var itemName = ""
        public var itemTypeName = ""
        public var categoryName = ""
        public var colorName = ""

        public init() {}
    }

    /// A lot: a quantity of one item in one color and condition, with its selling details.
    public struct Lot: Identifiable, Hashable, Sendable {
        /// Session identity (not persisted); keys the inventory's difference base.
        public internal(set) var id: UUID

        /// Setting both `item` and `color` clears `incomplete`.
        public var item: Item? { didSet { dropIncompleteIfResolved() } }
        public var color: Color? { didSet { dropIncompleteIfResolved() } }
        /// Non-nil while the item or color is unknown to the catalog.
        public var incomplete: Incomplete?

        public var status = Status.include
        public var condition = Condition.new
        public var subCondition = SubCondition.none
        public var quantity = 0
        /// Items already there (Build: have of `quantity` needed; Purchase: received of `quantity`
        /// ordered). Our addition (`Have` in `.bsx`, `QTYFILLED` in wanted lists); other `.bsx` readers ignore it.
        public var have = 0 { didSet { have = max(0, have) } }
        public var bulkQuantity = 1 { didSet { bulkQuantity = max(1, bulkQuantity) } }
        public var price = 0.0
        /// Always three entries (BrickLink's TQ1-3/TP1-3).
        public var tierPrices = Array(repeating: TierPrice(), count: 3) {
            didSet {
                if tierPrices.count != 3 {
                    tierPrices = Array((tierPrices + Array(repeating: TierPrice(), count: 3)).prefix(3))
                }
            }
        }
        /// Sale percentage, -99...100.
        public var sale = 0 { didSet { sale = min(max(sale, -99), 100) } }
        public var cost = 0.0
        public var comments = ""
        public var remarks = ""
        public var retain = false
        public var stockroom = Stockroom.none
        /// BrickLink username the lot is reserved for.
        public var reserved = ""
        /// BrickLink store inventory id (0 = not in a store).
        public var lotID: UInt32 = 0

        public var alternate = false
        public var alternateID = 0
        public var counterPart = false

        public var markerText = ""
        public var markerColor: RGBA?
        public var dateAdded: Date?
        public var dateLastSold: Date?

        /// Per-unit weight in grams overriding the catalog's (0 = use the catalog weight).
        public var customWeight = 0.0 { didSet { if !(customWeight > 0) { customWeight = 0 } } }

        public init(id: UUID = UUID(), item: Item? = nil, color: Color? = nil) {
            self.id = id
            self.item = item
            self.color = color
        }

        mutating func dropIncompleteIfResolved() {
            if item != nil, color != nil, incomplete != nil { incomplete = nil }
        }

        /// A copy with a new identity.
        public func duplicated() -> Lot {
            var copy = self
            copy.id = UUID()
            return copy
        }

        // MARK: Derived values (unresolved lots answer from their raw references)

        public var category: Category? { item?.category }
        public var itemType: ItemType? { item?.itemType }

        public var itemID: String { item?.id ?? incomplete?.itemID ?? "" }
        public var itemName: String { item?.name ?? incomplete?.itemName ?? "" }
        public var itemTypeID: Character? { item != nil ? itemType?.id : incomplete?.itemTypeID }
        public var itemTypeName: String { item != nil ? itemType?.name ?? "" : incomplete?.itemTypeName ?? "" }
        public var colorID: UInt32 { color?.id ?? incomplete?.colorID ?? 0 }
        public var colorName: String { color?.name ?? incomplete?.colorName ?? "" }
        public var categoryID: UInt32 { item != nil ? category?.id ?? 0 : incomplete?.categoryID ?? 0 }
        public var categoryName: String { item != nil ? category?.name ?? "" : incomplete?.categoryName ?? "" }

        public var isIncomplete: Bool { incomplete != nil }
        public var isMarked: Bool { !markerText.isEmpty || markerColor != nil }
        public var hasCustomWeight: Bool { customWeight > 0 }

        /// Per-unit weight in grams.
        public var weight: Double { hasCustomWeight ? customWeight : item?.weight ?? 0 }

        /// Weight of the whole lot in grams. Setting it stores the per-unit share as the custom weight
        /// (a lot without items counts as one unit); a non-positive total goes back to the catalog weight.
        public var totalWeight: Double {
            get { weight * Double(quantity) }
            set {
                let units = max(abs(quantity), 1)
                customWeight = newValue > 0 ? newValue / Double(units) : 0
            }
        }

        public var total: Double { price * Double(quantity) }

        /// Every value a file stores for the lot, without its session identity and the part-out
        /// bookkeeping (alternate/counterpart). Items and colors are kept as BrickLink ids, so a lot read
        /// before a catalog update equals one resolved after it, and unresolved lots compare by their raw
        /// references. Money and weights are kept to a millionth, so tiny floating-point noise compares equal.
        public struct Content: Hashable, Sendable {
            var itemTypeID: Character?
            var itemID: String
            var colorID: UInt32
            var status: Status
            var condition: Condition
            var subCondition: SubCondition
            var quantity: Int
            var have: Int
            var bulkQuantity: Int
            var price: Int64
            var tiers: [Int64]
            var sale: Int
            var cost: Int64
            var customWeight: Int64
            var comments: String
            var remarks: String
            var reserved: String
            var retain: Bool
            var stockroom: Stockroom
            var lotID: UInt32
            var markerText: String
            var markerColor: RGBA?
            var dateAdded: Date?
            var dateLastSold: Date?
        }

        public var content: Content {
            func micro(_ value: Double) -> Int64 { Int64((finite(value) * 1_000_000).rounded()) }
            return Content(
                itemTypeID: itemTypeID, itemID: itemID, colorID: colorID,
                status: status, condition: condition, subCondition: subCondition,
                quantity: quantity, have: have, bulkQuantity: bulkQuantity,
                price: micro(price), tiers: tierPrices.flatMap { [Int64($0.quantity), micro($0.price)] },
                sale: sale, cost: micro(cost), customWeight: micro(customWeight),
                comments: comments, remarks: remarks, reserved: reserved, retain: retain, stockroom: stockroom,
                lotID: lotID, markerText: markerText, markerColor: markerColor,
                dateAdded: dateAdded, dateLastSold: dateLastSold)
        }
    }
}

/// Whether two amounts are equal up to floating-point noise: within a trillionth of the larger one.
public func fuzzyEqual(_ a: Double, _ b: Double) -> Bool {
    a == b || abs(a - b) <= max(abs(a), abs(b)) * 1e-12
}

/// `d`, or 0 when it's NaN or infinite.
func finite(_ d: Double) -> Double { d.isFinite ? d : 0 }
