import BrickCore
import Foundation

extension BrickLink.Inventory {
    /// A lot as the table shows it: with its position in the inventory and its difference base.
    public struct Row: Identifiable, Sendable {
        public var lot: BrickLink.Lot
        /// Position in `Inventory.lots` (the Index column).
        public var index: Int
        /// The lot's difference base; `nil` if it was added since.
        public var base: BrickLink.Lot?
        /// What a merge with the store couldn't settle (`Inventory.conflict(for:)`).
        public var conflict: MergeConflict?

        public var id: BrickLink.Lot.ID { lot.id }

        public init(lot: BrickLink.Lot, index: Int, base: BrickLink.Lot?, conflict: MergeConflict? = nil) {
            self.lot = lot
            self.index = index
            self.base = base
            self.conflict = conflict
        }

        /// Store-relevant values differ from the difference base (see `Inventory.isChanged`).
        public var isChanged: Bool { base.map { BrickLink.Inventory.isChanged(lot, base: $0) } ?? false }
    }

    /// The lots matching `filters`, in inventory order.
    /// Stops early (returning a partial result) when the calling task is cancelled.
    public func rows(matching filters: [BrickLink.Filter] = []) -> [Row] {
        let matcher = BrickLink.Filter.Matcher(filters)
        var result: [Row] = []
        for (index, lot) in lots.enumerated() {
            if index % 64 == 0, Task.isCancelled { break }
            let row = self.row(lot, at: index)
            if matcher.matches(row) { result.append(row) }
        }
        return result
    }

    /// The row of the lot at `index` in `lots`.
    public func row(at index: Int) -> Row { row(lots[index], at: index) }

    private func row(_ lot: BrickLink.Lot, at index: Int) -> Row {
        Row(lot: lot, index: index, base: differenceBase[lot.id], conflict: conflicts.isEmpty ? nil : conflict(for: lot))
    }

    /// Totals over some rows: for the status bar, the inspector and edit previews.
    public struct Statistics: Hashable, Sendable {
        public var lots = 0
        public var items = 0
        /// Price × quantity, summed.
        public var value = 0.0
        /// What the lots bring in at worst: each at its lowest tier price the quantity reaches, less its sale.
        public var minValue = 0.0
        /// Unit cost × quantity, summed.
        public var cost = 0.0
        /// Grams; a lower bound when `isWeightMissing`.
        public var weight = 0.0
        /// Some lots have no weight.
        public var isWeightMissing = false
        /// Problem columns (`Lot.errorFields`), summed over the lots.
        public var errors = 0
        /// Columns changed since the difference base (`Row.differenceFields`), summed over the lots.
        public var differences = 0
        /// Lots whose item or color isn't in the catalog.
        public var incomplete = 0

        /// - Parameters:
        ///   - ignoreExcluded: Skip `.exclude` lots, as exports do.
        ///   - ignorePriceAndQuantityErrors: Count only item and color problems (update uploads may set
        ///     quantities and prices to zero).
        public init(_ rows: some Sequence<Row>, ignoreExcluded: Bool = true, ignorePriceAndQuantityErrors: Bool = false) {
            for row in rows where !(ignoreExcluded && row.lot.status == .exclude) {
                include(row.lot, onlyCatalogErrors: ignorePriceAndQuantityErrors)
                differences += row.differenceFields.count
            }
        }

        /// Lots outside an inventory: nothing to compare with, so no differences.
        public init(lots: some Sequence<BrickLink.Lot>, ignoreExcluded: Bool = true) {
            for lot in lots where !(ignoreExcluded && lot.status == .exclude) {
                include(lot, onlyCatalogErrors: false)
            }
        }

        private mutating func include(_ lot: BrickLink.Lot, onlyCatalogErrors: Bool) {
            let count = Double(lot.quantity)
            lots += 1
            items += lot.quantity
            value += lot.total
            minValue += Self.lowestUnitPrice(of: lot) * count
            cost += lot.cost * count
            if lot.weight > 0 {
                weight += lot.totalWeight
            } else {
                isWeightMissing = true
            }
            var problems = lot.errorFields
            if onlyCatalogErrors { problems.formIntersection(BrickLink.ListingRule.catalogFields) }
            errors += problems.count
            if lot.isIncomplete { incomplete += 1 }
        }

        /// The price after the deepest tier the lot's quantity reaches, then the sale percentage.
        private static func lowestUnitPrice(of lot: BrickLink.Lot) -> Double {
            let reached = lot.tierPrices.filter { $0.quantity > 0 && $0.quantity <= lot.quantity && $0.price > 0 }
            let unit = reached.map(\.price).min().map { min($0, lot.price) } ?? lot.price
            return unit * (100 - Double(lot.sale)) / 100
        }
    }

    public var statistics: Statistics { Statistics(rows()) }
}

extension BrickLink {
    /// Sorts table rows by one field (a `Table` column's `sortUsing:`).
    public struct LotComparator: SortComparator, Hashable, Sendable {
        public var field: LotField
        public var order: SortOrder

        public init(_ field: LotField, order: SortOrder = .forward) {
            self.field = field
            self.order = order
        }

        public func compare(_ lhs: Inventory.Row, _ rhs: Inventory.Row) -> ComparisonResult {
            let result = field.compare(lhs, rhs)
            return order == .forward ? result : result.reversed
        }
    }
}

extension ComparisonResult {
    var reversed: ComparisonResult {
        switch self {
        case .orderedAscending: .orderedDescending
        case .orderedDescending: .orderedAscending
        case .orderedSame: .orderedSame
        }
    }
}
