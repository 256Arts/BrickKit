import Foundation
import Testing
@testable import BrickCore
@testable import BrickInventoryTools

private func lot(_ id: String = "3001", color: UInt32 = 1, quantity: Int = 1, price: Double = 0,
                 remarks: String = "") -> BrickLink.Lot {
    var lot = BrickLink.Lot()
    var incomplete = BrickLink.Incomplete()
    incomplete.itemID = id
    incomplete.itemTypeID = "P"
    incomplete.colorID = color
    lot.incomplete = incomplete
    lot.quantity = quantity
    lot.price = price
    lot.remarks = remarks
    return lot
}

@Suite struct LotMergeTests {
    @Test func sameLot() {
        #expect(lot().canBeMerged(with: lot(quantity: 5)))
        #expect(!lot().canBeMerged(with: lot(color: 2)))
        #expect(!lot().canBeMerged(with: lot("3002")))
        var used = lot()
        used.condition = .used
        #expect(!lot().canBeMerged(with: used))
        var extra = lot()
        extra.status = .extra
        #expect(lot().canBeMerged(with: extra))
        var excluded = lot()
        excluded.status = .exclude
        #expect(!lot().canBeMerged(with: excluded))
        let one = lot()
        #expect(!one.canBeMerged(with: one))
    }

    @Test func policyTable() {
        #expect(BrickLink.FieldMergeModes.possibleModes(for: .price) == [.copy, .merge, .mergeAverage])
        #expect(BrickLink.FieldMergeModes.possibleModes(for: .remarks) == [.copy, .merge, .mergeText])
        #expect(BrickLink.FieldMergeModes.possibleModes(for: .quantity).isEmpty)
        #expect(BrickLink.FieldMergeModes(.ignore).isEmpty)
        let combined = BrickLink.FieldMergeModes(.mergeText)
        #expect(combined[.price] == .mergeAverage)
        #expect(combined[.color] == .ignore)
        #expect(combined.modes[.remarks] == .mergeText)
        #expect(combined.modes[.dateAdded] == .merge)
        #expect(combined[.retain] == .copy)
        #expect(combined[.bulk] == .merge)
        let filling = BrickLink.FieldMergeModes(.merge)
        #expect(filling[.price] == .merge && filling[.remarks] == .merge && filling[.retain] == .copy)
        #expect(BrickLink.FieldMergeModes([.price: .mergeText, .cost: .copy]).modes == [.cost: .copy])
    }

    @Test func mergesFieldByField() {
        var target = lot(quantity: 3, price: 1, remarks: "A01")
        var modes = BrickLink.FieldMergeModes([.price: .mergeAverage, .remarks: .mergeText])
        let merged = target.merge(lot(quantity: 1, price: 5, remarks: "B02, A01"), modes: modes)
        #expect(merged)
        #expect(target.price == 2)
        #expect(target.remarks == "A01, B02")
        #expect(target.quantity == 3)

        modes.rounding = .minorUnit
        var rounded = lot(quantity: 2, price: 1)
        rounded.merge(lot(quantity: 1, price: 0.5), modes: modes)
        #expect(rounded.price == 0.83)

        // An unset incoming value doesn't wipe the target's.
        var priced = lot(price: 2, remarks: "A01")
        let changed = priced.merge(lot(), modes: BrickLink.FieldMergeModes(.copy))
        #expect(!changed)
        #expect(priced.price == 2 && priced.remarks == "A01")

        // Fill if empty.
        var empty = lot(price: 0, remarks: "A01")
        empty.merge(lot(price: 3, remarks: "B02"), modes: BrickLink.FieldMergeModes(.merge))
        #expect(empty.price == 3 && empty.remarks == "A01")
    }

    @Test func removesStandaloneTags() {
        #expect(BrickLink.Lot.removeTag("A01", from: "A01, B02") == "B02")
        #expect(BrickLink.Lot.removeTag("B02", from: "A01, B02, C03") == "A01, C03")
        #expect(BrickLink.Lot.removeTag("sal", from: "for sale") == "for sale")
        #expect(BrickLink.Lot.removeTag("box", from: "box  sealed box") == "sealed")
    }
}
