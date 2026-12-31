import BrickCore
import Foundation

extension BrickLink {
    /// Something BrickLink would refuse when the lot is listed: an unknown item, nothing to sell, no price, or
    /// price breaks that aren't real breaks. Tiers are numbered from 0, as in `TierPrices`.
    public enum ListingProblem: Hashable, Sendable {
        /// The item or its color isn't in the catalog.
        case notInCatalog
        /// The quantity is zero or less.
        case noQuantity
        /// A lot for sale has no price.
        case noPrice
        /// The tier is used but an earlier one isn't; BrickLink fills tiers in order.
        case tierSkipped(Int)
        /// The tier doesn't start at more items than the tier before it.
        case tierQuantityNotRising(Int)
        /// The tier is used without a price.
        case tierUnpriced(Int)
        /// The tier's price isn't lower than the price before it.
        case tierPriceNotFalling(Int)

        /// The columns to mark.
        public var fields: Set<LotField> {
            switch self {
            case .notInCatalog: [.itemID, .color]
            case .noQuantity: [.quantity]
            case .noPrice: [.price]
            case let .tierSkipped(tier), let .tierQuantityNotRising(tier): [LotField.tierQuantityFields[tier]]
            case let .tierUnpriced(tier), let .tierPriceNotFalling(tier): [LotField.tierPriceFields[tier]]
            }
        }

        public var message: String {
            switch self {
            case .notInCatalog:
                String(localized: "This item or color isn't in the catalog.")
            case .noQuantity:
                String(localized: "A listing needs at least one item.")
            case .noPrice:
                String(localized: "A listing for sale needs a price.")
            case let .tierSkipped(tier):
                String(localized: "Tier \(tier + 1) is used, but tier \(tier) isn't.")
            case let .tierQuantityNotRising(tier):
                tier == 0
                    ? String(localized: "Tier 1 has to start above one item.")
                    : String(localized: "Tier \(tier + 1) has to start at more items than tier \(tier).")
            case let .tierUnpriced(tier):
                String(localized: "Tier \(tier + 1) needs a price.")
            case let .tierPriceNotFalling(tier):
                tier == 0
                    ? String(localized: "Tier 1 has to be cheaper than the price.")
                    : String(localized: "Tier \(tier + 1) has to be cheaper than tier \(tier).")
            }
        }
    }
}

extension BrickLink.LotField {
    static let tierQuantityFields: [Self] = [.tierQ1, .tierQ2, .tierQ3]
    static let tierPriceFields: [Self] = [.tierP1, .tierP2, .tierP3]
}

extension BrickLink.Lot {
    /// What BrickLink would refuse about this lot as a listing. Excluded lots aren't listed, so they have none;
    /// extras aren't for sale, so they need no price.
    public var listingProblems: [BrickLink.ListingProblem] {
        guard status != .exclude else { return [] }
        var problems: [BrickLink.ListingProblem] = []
        if !reference.isResolved { problems.append(.notInCatalog) }
        if quantity < 1 { problems.append(.noQuantity) }
        if status == .include, price == 0 { problems.append(.noPrice) }

        // Each used tier has to sell more items for less than the step before it. A tier is judged against
        // the last used one, so one bad tier doesn't make the ones after it look wrong too.
        var floorQuantity = 1, ceilingPrice = millionths(price)
        var sawUnusedTier = false
        for (tier, step) in tierPrices.enumerated() {
            guard step.quantity > 0 else { sawUnusedTier = true; continue }
            if sawUnusedTier {
                problems.append(.tierSkipped(tier))
            } else if step.quantity <= floorQuantity {
                problems.append(.tierQuantityNotRising(tier))
            }
            let stepPrice = millionths(step.price)
            if stepPrice == 0 {
                problems.append(.tierUnpriced(tier))
            } else if ceilingPrice > 0, stepPrice >= ceilingPrice {
                problems.append(.tierPriceNotFalling(tier))
            }
            floorQuantity = max(floorQuantity, step.quantity)
            if stepPrice > 0 { ceilingPrice = stepPrice }
        }
        return problems
    }

    /// The columns of `listingProblems`, for marking cells.
    public var errorFields: Set<BrickLink.LotField> {
        listingProblems.reduce(into: []) { $0.formUnion($1.fields) }
    }
}
