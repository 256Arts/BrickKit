import BrickCore
import Foundation

extension BrickLink {
    public enum SubCondition: String, Hashable, Sendable, CaseIterable, Codable {
        case none, complete, incomplete, sealed
    }

    public enum Stockroom: String, Hashable, Sendable, CaseIterable, Codable {
        case none, a, b, c
    }

    /// Whether a lot counts towards the inventory (`exclude` lots are skipped by every export).
    public enum Status: String, Hashable, Sendable, CaseIterable, Codable {
        case include, exclude, extra
    }

    /// One price break: buyers of at least `quantity` pay `price` per unit. Both stay finite and
    /// non-negative; a tier with quantity 0 is unused.
    public struct TierPrice: Hashable, Sendable {
        public var quantity: Int { didSet { quantity = max(0, quantity) } }
        public var price: Double { didSet { price = Lot.money(price) } }

        public init(quantity: Int = 0, price: Double = 0) {
            self.quantity = max(0, quantity)
            self.price = Lot.money(price)
        }
    }

    /// BrickLink's three price breaks, always all present (unused ones are empty).
    public struct TierPrices: Hashable, Sendable, RandomAccessCollection, MutableCollection {
        public static let count = 3

        public var first = TierPrice(), second = TierPrice(), third = TierPrice()

        public init() {}

        public init(_ first: TierPrice, _ second: TierPrice, _ third: TierPrice) {
            (self.first, self.second, self.third) = (first, second, third)
        }

        public var startIndex: Int { 0 }
        public var endIndex: Int { Self.count }

        public subscript(position: Int) -> TierPrice {
            get {
                switch position {
                case 0: first
                case 1: second
                case 2: third
                default: preconditionFailure("tier \(position) is out of range 0..<3")
                }
            }
            set {
                switch position {
                case 0: first = newValue
                case 1: second = newValue
                case 2: third = newValue
                default: preconditionFailure("tier \(position) is out of range 0..<3")
                }
            }
        }

        /// Whether any tier is in use.
        public var isUsed: Bool { contains { $0.quantity > 0 } }
    }

    /// One line of an inventory: what it refers to (`reference`) plus what's known about the stock.
    ///
    /// Setters keep values inside what BrickLink accepts: money is finite and non-negative, bulk is at
    /// least 1, sale is a percentage from 0 to 99, `have` and the custom weight can't go negative.
    /// `quantity` is unrestricted: negative quantities are how shortfalls and subtractions are expressed.
    public struct Lot: Identifiable, Hashable, Sendable {
        /// Session identity; copies made with `duplicated()` get their own.
        public internal(set) var id: UUID

        public var reference: Reference

        public var status = Status.include
        public var condition = Condition.new
        public var subCondition = SubCondition.none
        public var quantity = 0
        /// Items on hand against `quantity` (Build and Purchase inventories).
        public var have = 0 { didSet { have = max(0, have) } }
        public var bulkQuantity = 1 { didSet { bulkQuantity = max(1, bulkQuantity) } }
        public var price = 0.0 { didSet { price = Self.money(price) } }
        public var tierPrices = TierPrices()
        /// Percent off, 0...99.
        public var sale = 0 { didSet { sale = min(max(sale, 0), 99) } }
        public var cost = 0.0 { didSet { cost = Self.money(cost) } }
        public var comments = ""
        public var remarks = ""
        public var retain = false
        public var stockroom = Stockroom.none
        /// Username the lot is reserved for.
        public var reserved = ""
        /// BrickLink's id for a store lot; 0 for lots that aren't in a store.
        public var lotID: UInt32 = 0

        public var alternate = false
        public var alternateID = 0
        public var counterPart = false

        public var markerText = ""
        public var markerColor: RGBA?
        public var dateAdded: Date?
        public var dateLastSold: Date?
        /// Grams per unit; 0 = use the catalog weight.
        public var customWeight = 0.0 { didSet { customWeight = customWeight.isFinite && customWeight > 0 ? customWeight : 0 } }

        public init(id: UUID = UUID(), reference: Reference = .unresolved(RawReference())) {
            self.id = id
            self.reference = reference
        }

        /// A resolved lot. A missing color (a catalog without color 0) leaves the lot unresolved.
        public init(id: UUID = UUID(), item: Item, color: Color?) {
            self.init(id: id, reference: color.map { .resolved(item, .color($0)) } ?? .unresolved(Reference.resolved(item, .any).raw))
        }

        /// A copy with a fresh identity that isn't tied to a store lot.
        public func duplicated() -> Lot {
            var copy = self
            copy.id = UUID()
            copy.lotID = 0
            return copy
        }

        static func money(_ value: Double) -> Double { value.isFinite && value > 0 ? value : 0 }

        // MARK: Reference accessors

        public var item: Item? { reference.item }
        public var colorChoice: ColorChoice? { reference.colorChoice }
        public var color: Color? { reference.color }
        public var category: Category? { reference.category }
        public var itemType: ItemType? { reference.itemType }

        // The catalog's values when resolved (only then is `reference.raw` built from the item), else the source's.
        public var itemID: String { item?.id ?? reference.raw.itemID }
        public var itemName: String { item?.name ?? reference.raw.itemName }
        public var itemTypeID: Character? { item?.itemTypeID ?? reference.raw.itemTypeID }
        public var itemTypeName: String { item.map { $0.itemType?.name ?? "" } ?? reference.raw.itemTypeName }
        public var categoryID: UInt32 { item.map { $0.category?.id ?? 0 } ?? reference.raw.categoryID }
        public var categoryName: String { item.map { $0.category?.name ?? "" } ?? reference.raw.categoryName }
        /// 0 for `any`; unresolved, what the source said (`Color.invalidID` when it named none).
        public var colorID: UInt32 { colorChoice?.id ?? reference.raw.colorID }
        /// Empty for `any` (callers pick their own wording) and for sources that named no color.
        public var colorName: String { colorChoice.map { $0.color?.name ?? "" } ?? reference.raw.colorName }

        public var isIncomplete: Bool { !reference.isResolved }

        /// Points the lot at `item`, keeping a compatible color: "any" stays any for colored items, other
        /// colors carry over, colorless items get color 0.
        public mutating func change(to item: Item) {
            if let choice = item.colorChoice(preferring: reference.colorChoice) {
                reference = .resolved(item, choice)
            } else {
                reference = .unresolved(Reference.resolved(item, .any).raw)
            }
        }

        /// Sets the color. `any` only applies to items that come in colors. On an unresolved lot only the raw
        /// color changes (the lot stays unresolved until its item does).
        public mutating func setColor(_ choice: ColorChoice) {
            switch reference {
            case let .resolved(item, _):
                if case .any = choice, item.itemType?.hasColors != true { return }
                reference = .resolved(item, choice)
            case var .unresolved(raw):
                (raw.colorID, raw.colorName) = choice.color.map { ($0.id, $0.name) } ?? (Color.invalidID, "")
                reference = .unresolved(raw)
            }
        }

        // MARK: Derived values

        public var isMarked: Bool { !markerText.isEmpty || markerColor != nil }
        public var hasCustomWeight: Bool { customWeight > 0 }

        /// Grams per unit: the custom weight, else the catalog's.
        public var weight: Double { hasCustomWeight ? customWeight : item?.weight ?? 0 }

        /// Grams for the whole lot (negative quantities count as their size). Setting it spreads the
        /// weight over the quantity as a custom weight; anything not positive clears the custom weight.
        public var totalWeight: Double {
            get { weight * Double(quantity.magnitude) }
            set {
                guard newValue.isFinite, newValue > 0 else { customWeight = 0; return }
                customWeight = newValue / Double(max(quantity.magnitude, 1))
            }
        }

        public var total: Double { price * Double(quantity) }

        /// What a lot is, without its identity or bookkeeping: two lots with equal content are the same
        /// listing. Amounts compare in millionths so floating-point noise doesn't count.
        public struct Content: Hashable, Sendable {
            var reference: RawReference
            var isAnyColor: Bool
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
            var raw = reference.raw
            if reference.isResolved { (raw.itemName, raw.itemTypeName, raw.categoryName, raw.colorName) = ("", "", "", "") }
            return Content(
                reference: raw, isAnyColor: reference.colorChoice == .any,
                status: status, condition: condition, subCondition: subCondition,
                quantity: quantity, have: have, bulkQuantity: bulkQuantity,
                price: millionths(price), tiers: tierPrices.flatMap { [Int64($0.quantity), millionths($0.price)] },
                sale: sale, cost: millionths(cost), customWeight: millionths(customWeight),
                comments: comments, remarks: remarks, reserved: reserved, retain: retain, stockroom: stockroom,
                lotID: lotID, markerText: markerText, markerColor: markerColor,
                dateAdded: dateAdded, dateLastSold: dateLastSold)
        }
    }
}

extension BrickLink.Catalog {
    /// Resolves a lot that still holds a raw reference; resolved lots are left alone.
    /// A lot whose reference fails stays unresolved with its raw values untouched.
    @discardableResult
    public func resolve(_ lot: inout BrickLink.Lot, asOf snapshot: BrickLink.ChangelogSnapshot = .unknown,
                        allowsAnyColor: Bool = false) -> BrickLink.ResolveResult {
        guard case let .unresolved(raw) = lot.reference else { return .direct }
        let resolution = resolution(of: raw, asOf: snapshot, allowsAnyColor: allowsAnyColor)
        lot.reference = resolution.reference(keeping: raw)
        return resolution.result
    }
}

/// Whether two amounts are equal up to floating-point noise: within a trillionth of the larger one.
public func fuzzyEqual(_ a: Double, _ b: Double) -> Bool {
    a == b || abs(a - b) <= max(abs(a), abs(b)) * 1e-12
}

/// An amount in whole millionths, so values that differ only by floating-point noise are equal.
func millionths(_ value: Double) -> Int64 { Int64(exactly: (value * 1_000_000).rounded()) ?? (value < 0 ? .min : .max) }

/// `d`, or 0 when it's NaN or infinite.
func finite(_ d: Double) -> Double { d.isFinite ? d : 0 }
