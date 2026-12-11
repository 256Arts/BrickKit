import BrickCore
import Foundation

extension BrickLink.LotField {
    /// The columns BrickLink keeps for a store lot: what uploads send and store syncs merge. Everything else
    /// (status, marker, custom weight, reservation, dates) is local or BrickLink's own bookkeeping.
    public static let storeFields: [Self] = [
        .itemID, .color, .condition, .quantity, .bulk, .price, .cost, .sale,
        .tierQ1, .tierP1, .tierQ2, .tierP2, .tierQ3, .tierP3,
        .retain, .stockroom, .remarks, .comments,
    ]

    /// The columns a row marks as changed: the store's, plus `have`, which isn't uploaded but would be lost
    /// if the lots were replaced by a fresh download.
    public static let trackedFields: [Self] = storeFields + [.have]

    /// The column's value reduced to what counts as a change, or `nil` for columns that aren't tracked.
    /// Money compares in millionths, so arithmetic noise isn't a change; the item compares by type and id,
    /// the color by id and whether it's "any"; the condition includes its completeness.
    func trackedValue(of lot: BrickLink.Lot) -> AnyHashable? {
        switch self {
        case .itemID: AnyHashable([lot.itemTypeID.map(String.init) ?? "", lot.itemID])
        case .color: AnyHashable([AnyHashable(lot.colorID), AnyHashable(lot.colorChoice == .any)])
        case .condition: AnyHashable([AnyHashable(lot.condition), AnyHashable(lot.subCondition)])
        case .quantity: AnyHashable(lot.quantity)
        case .have: AnyHashable(lot.have)
        case .bulk: AnyHashable(lot.bulkQuantity)
        case .price: AnyHashable(millionths(lot.price))
        case .cost: AnyHashable(millionths(lot.cost))
        case .sale: AnyHashable(lot.sale)
        case .tierQ1, .tierQ2, .tierQ3: AnyHashable(lot.tierPrices[Self.tierQuantityFields.firstIndex(of: self)!].quantity)
        case .tierP1, .tierP2, .tierP3: AnyHashable(millionths(lot.tierPrices[Self.tierPriceFields.firstIndex(of: self)!].price))
        case .retain: AnyHashable(lot.retain)
        case .stockroom: AnyHashable(lot.stockroom)
        case .remarks: AnyHashable(lot.remarks)
        case .comments: AnyHashable(lot.comments)
        default: nil
        }
    }

    /// Whether this tracked column differs between `base` and `lot`; always false for untracked columns.
    public func hasChanged(from base: BrickLink.Lot, to lot: BrickLink.Lot) -> Bool {
        trackedValue(of: lot) != trackedValue(of: base)
    }
}

extension BrickLink.Inventory.Row {
    /// The tracked columns that differ from the base; empty for lots added since it was taken.
    public var differenceFields: Set<BrickLink.LotField> {
        guard let base else { return [] }
        return Set(BrickLink.LotField.trackedFields.lazy.filter { $0.hasChanged(from: base, to: self.lot) })
    }

    /// Whether `field` differs from the base.
    public func isChanged(_ field: BrickLink.LotField) -> Bool {
        base.map { field.hasChanged(from: $0, to: lot) } ?? false
    }

    /// The base as a row of its own (to show the values before the change); `nil` without a base.
    public var baseRow: Self? {
        base.map { Self(lot: $0, index: index, base: $0) }
    }
}
