import BrickCore
import Foundation

extension BrickLink.Inventory {
    /// A lot as the table shows it: the lot, where it sits in the inventory, and what it's compared with.
    public struct Row: Identifiable, Sendable {
        public var lot: BrickLink.Lot
        /// Position in `Inventory.lots`.
        public var index: Int
        /// The lot's difference base; `nil` for lots added since it was taken.
        public var base: BrickLink.Lot?
        /// What the last store sync couldn't merge (see `Inventory.conflict(for:)`).
        public var conflict: MergeConflict?

        public var id: BrickLink.Lot.ID { lot.id }

        public init(lot: BrickLink.Lot, index: Int, base: BrickLink.Lot?, conflict: MergeConflict? = nil) {
            self.lot = lot
            self.index = index
            self.base = base
            self.conflict = conflict
        }

        /// Whether an upload would send something for this lot (see `Inventory.isChanged(_:base:)`).
        public var isChanged: Bool {
            guard let base else { return false }
            return BrickLink.Inventory.isChanged(lot, base: base)
        }
    }

    /// The lot at `index` with its base and conflict.
    public func row(at index: Int) -> Row {
        let lot = lots[index]
        return Row(lot: lot, index: index, base: differenceBase[lot.id], conflict: conflicts.isEmpty ? nil : conflict(for: lot))
    }

    /// Rows for the lots passing every filter, in inventory order.
    public func rows(matching filters: [BrickLink.Filter] = []) -> [Row] {
        let matcher = LotFilterMatcher(filters)
        return lots.indices.lazy.map(row(at:)).filter(matcher.matches)
    }
}

extension BrickLink {
    /// Sorts rows by one column. Rows whose values tie stay in inventory order in either direction.
    public struct LotComparator: SortComparator, Hashable, Sendable {
        public var field: LotField
        public var order: SortOrder

        public init(_ field: LotField, order: SortOrder = .forward) {
            self.field = field
            self.order = order
        }

        public func compare(_ lhs: Inventory.Row, _ rhs: Inventory.Row) -> ComparisonResult {
            switch field.compareValues(lhs, rhs) {
            case .orderedSame:
                lhs.index == rhs.index ? .orderedSame : lhs.index < rhs.index ? .orderedAscending : .orderedDescending
            case let result where order == .forward:
                result
            case .orderedAscending:
                .orderedDescending
            case .orderedDescending:
                .orderedAscending
            }
        }
    }
}
