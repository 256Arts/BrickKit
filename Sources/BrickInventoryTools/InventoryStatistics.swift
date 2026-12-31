import BrickCore
import Foundation

extension BrickLink.Inventory {
    /// Totals over some rows (the whole inventory, a selection, an edit's before and after), summed from the
    /// table's own column values so they always agree with what the columns show. Money is in the inventory's
    /// currency, weight in grams. Excluded lots are left out unless asked for, like every export leaves them out.
    public struct Statistics: Hashable, Sendable {
        public var lots = 0
        /// Sum of the quantity column.
        public var items = 0
        /// Sum of the total column (price × quantity).
        public var value = 0.0
        /// What the lots bring in when every buyer gets the deepest price break their lot reaches, less the sale.
        public var lowestValue = 0.0
        /// Cost × quantity, summed.
        public var cost = 0.0
        /// Sum of the total weight column over the lots that have a weight.
        public var weight = 0.0
        /// Lots with neither a catalog nor a custom weight; `weight` doesn't include them.
        public var lotsWithoutWeight = 0
        /// Lots in the Needs Attention scope (see `Row.attention(purpose:)`).
        public var lotsNeedingAttention = 0
        /// Lots an upload would update (see `Row.isChanged`).
        public var changedLots = 0
        /// Lots whose item or color isn't resolved against the catalog.
        public var incompleteLots = 0

        public init() {}

        /// - Parameter purpose: Decides what needs attention (only store lots need a price).
        public init(_ rows: some Sequence<Row>, purpose: BrickLink.InventoryPurpose = .store, includesExcluded: Bool = false) {
            for row in rows where includesExcluded || row.lot.status != .exclude {
                add(row, purpose: purpose)
            }
        }

        /// Totals of lots without a difference base (nothing counts as changed).
        public init(lots: some Sequence<BrickLink.Lot>, purpose: BrickLink.InventoryPurpose = .store, includesExcluded: Bool = false) {
            self.init(lots.enumerated().lazy.map { Row(lot: $1, index: $0, base: nil) }, purpose: purpose, includesExcluded: includesExcluded)
        }

        private mutating func add(_ row: Row, purpose: BrickLink.InventoryPurpose) {
            func column(_ field: BrickLink.LotField) -> Double { field.number(row) ?? 0 }

            lots += 1
            items += row.lot.quantity
            value += column(.total)
            lowestValue += Self.lowestUnitPrice(of: row.lot) * Double(row.lot.quantity)
            cost += column(.cost) * column(.quantity)
            if column(.weight) > 0 {
                weight += column(.totalWeight)
            } else {
                lotsWithoutWeight += 1
            }
            if !row.attention(purpose: purpose).isEmpty { lotsNeedingAttention += 1 }
            if row.isChanged { changedLots += 1 }
            if row.lot.isIncomplete { incompleteLots += 1 }
        }

        /// The cheapest unit price on offer for the whole lot: the price or the deepest tier the lot's quantity
        /// reaches, whichever is lower, less the sale.
        static func lowestUnitPrice(of lot: BrickLink.Lot) -> Double {
            let reached = lot.tierPrices.filter { $0.quantity > 0 && $0.quantity <= lot.quantity && $0.price > 0 }
            let best = reached.map(\.price).min().map { min($0, lot.price) } ?? lot.price
            return best * Double(100 - lot.sale) / 100
        }
    }

    /// Totals of the whole inventory.
    public var statistics: Statistics { Statistics(rows(), purpose: purpose) }
}
