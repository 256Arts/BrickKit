import BrickCore
import Foundation

extension BrickLink {
    /// A condition BrickLink puts on store listings, checked per lot to flag the column a seller has to fix.
    public struct ListingRule: Sendable {
        /// The column the problem shows in.
        public let field: LotField
        /// A short explanation for the seller.
        public let reason: String
        let breaks: @Sendable (Lot) -> Bool

        init(_ field: LotField, _ reason: String, breaks: @escaping @Sendable (Lot) -> Bool) {
            self.field = field
            self.reason = reason
            self.breaks = breaks
        }

        /// Every rule, in column order. Excluded lots aren't listed, so they're never checked.
        public static let all: [ListingRule] = [
            ListingRule(.itemID, String(localized: "The item isn’t in the catalog.")) { $0.item == nil },
            ListingRule(.color, String(localized: "The lot has no color.")) { $0.color == nil },
            ListingRule(.color, String(localized: "This type of item doesn’t come in colors.")) { lot in
                guard let type = lot.itemType, let color = lot.color else { return false }
                return !type.hasColors && color.id != 0
            },
            ListingRule(.quantity, String(localized: "The quantity can’t be zero.")) { $0.quantity == 0 },
            ListingRule(.price, String(localized: "Lots for sale need a price.")) { $0.status == .include && !($0.price > 0) },
        ] + (0 ..< 3).flatMap(tierRules)

        /// A tier is in use when it has a quantity; each one must start above the one before it and sell for
        /// less than it (the first one: less than the lot's price).
        private static func tierRules(_ tier: Int) -> [ListingRule] {
            let quantityField: LotField = [.tierQ1, .tierQ2, .tierQ3][tier]
            let priceField: LotField = [.tierP1, .tierP2, .tierP3][tier]
            return [
                ListingRule(quantityField, String(localized: "Each tier must start at a higher quantity than the one before.")) { lot in
                    let tiers = lot.tierPrices
                    guard tier > 0, tiers[tier].quantity > 0 else { return false }
                    return tiers[tier].quantity <= tiers[tier - 1].quantity
                },
                ListingRule(priceField, String(localized: "Each tier must be cheaper than the price before it.")) { lot in
                    let tiers = lot.tierPrices
                    guard tiers[tier].quantity > 0 else { return false }
                    let ceiling = tier == 0 ? lot.price : tiers[tier - 1].price
                    return !(tiers[tier].price < ceiling)
                },
            ]
        }

        /// Item and color problems only: what still matters for uploads that may zero quantities and prices.
        static let catalogFields: Set<LotField> = [.itemID, .color]
    }
}

extension BrickLink.Lot {
    /// The listing rules this lot breaks (none for excluded lots).
    public var brokenListingRules: [BrickLink.ListingRule] {
        status == .exclude ? [] : BrickLink.ListingRule.all.filter { $0.breaks(self) }
    }

    /// The columns BrickLink would reject this lot for.
    public var errorFields: Set<BrickLink.LotField> { Set(brokenListingRules.map(\.field)) }
}

extension BrickLink.LotField {
    /// The columns of the values a store upload sends (`Inventory.StoreField`), plus `have`: local, but lost if
    /// the lots were replaced by a download. Everything else (status, marker, weight, dates, derived columns) is
    /// never a difference.
    static let comparedWithBase: [Self] = {
        var seen = Set<Self>()
        return (BrickLink.Inventory.StoreField.allCases.flatMap(\.lotFields) + [.have]).filter { seen.insert($0).inserted }
    }()

    /// Whether this column's value differs between a lot and its difference base. Doubles compare with a
    /// tolerance; items compare by BrickLink id so unresolved lots compare too.
    func differs(_ lot: BrickLink.Lot, from base: BrickLink.Lot) -> Bool {
        switch self {
        case .itemID: lot.itemTypeID != base.itemTypeID || lot.itemID != base.itemID
        case .color: lot.colorID != base.colorID
        case .condition: lot.condition != base.condition || lot.subCondition != base.subCondition
        case .quantity: lot.quantity != base.quantity
        case .have: lot.have != base.have
        case .bulk: lot.bulkQuantity != base.bulkQuantity
        case .price: !fuzzyEqual(lot.price, base.price)
        case .cost: !fuzzyEqual(lot.cost, base.cost)
        case .sale: lot.sale != base.sale
        case .tierQ1: lot.tierPrices[0].quantity != base.tierPrices[0].quantity
        case .tierQ2: lot.tierPrices[1].quantity != base.tierPrices[1].quantity
        case .tierQ3: lot.tierPrices[2].quantity != base.tierPrices[2].quantity
        case .tierP1: !fuzzyEqual(lot.tierPrices[0].price, base.tierPrices[0].price)
        case .tierP2: !fuzzyEqual(lot.tierPrices[1].price, base.tierPrices[1].price)
        case .tierP3: !fuzzyEqual(lot.tierPrices[2].price, base.tierPrices[2].price)
        case .retain: lot.retain != base.retain
        case .stockroom: lot.stockroom != base.stockroom
        case .remarks: lot.remarks != base.remarks
        case .comments: lot.comments != base.comments
        default: false
        }
    }
}

extension BrickLink.Inventory.Row {
    /// The columns BrickLink would reject this lot for.
    public var errorFields: Set<BrickLink.LotField> { lot.errorFields }

    /// The compared columns whose values changed since the difference base (none for added lots).
    public var differenceFields: Set<BrickLink.LotField> {
        guard let base else { return [] }
        return Set(BrickLink.LotField.comparedWithBase.filter { $0.differs(lot, from: base) })
    }

    /// Whether one cell changed since the difference base.
    public func isChanged(_ field: BrickLink.LotField) -> Bool {
        guard let base else { return false }
        return field.differs(lot, from: base)
    }

    /// The difference base as a row, to show a cell's previous value.
    public var baseRow: Self? {
        base.map { Self(lot: $0, index: index, base: nil) }
    }
}
