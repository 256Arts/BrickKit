import Foundation
import Testing
@testable import BrickCore
@testable import BrickInventoryTools

private func lot(_ id: String = "3001", color: UInt32 = 1, quantity: Int = 1, price: Double = 0) -> BrickLink.Lot {
    var lot = BrickLink.Lot()
    var incomplete = BrickLink.RawReference()
    incomplete.itemID = id
    incomplete.itemTypeID = "P"
    incomplete.colorID = color
    lot.reference = .unresolved(incomplete)
    lot.quantity = quantity
    lot.price = price
    return lot
}

@Suite struct LotChecksTests {
    @Test func listingRules() {
        var l = lot(quantity: 0, price: 0)
        #expect(l.errorFields == [.itemID, .color, .quantity, .price])
        l.status = .extra // not for sale: no price needed
        #expect(!l.errorFields.contains(.price))
        l.status = .exclude
        #expect(l.errorFields.isEmpty)

        l = lot(quantity: 1, price: 1)
        l.tierPrices = .init(.init(quantity: 10, price: 0.9), .init(quantity: 10, price: 0.9), .init(quantity: 0, price: 5))
        #expect(l.errorFields == [.itemID, .color, .tierQ2, .tierP2])
        l.tierPrices[1] = .init(quantity: 20, price: 0.8)
        #expect(l.errorFields == [.itemID, .color])
        l.tierPrices[0].price = 1 // not below the price
        #expect(l.errorFields.contains(.tierP1))
        #expect(l.listingProblems.allSatisfy { !$0.message.isEmpty })

        l = lot(quantity: 30, price: 1)
        l.tierPrices = .init(.init(quantity: 1, price: 0.9), .init(), .init(quantity: 20, price: 0))
        #expect(l.listingProblems == [.notInCatalog, .tierQuantityNotRising(0), .tierSkipped(2), .tierUnpriced(2)])
        l.status = .extra
        l.price = 0 // extras need no price, but their tiers still have to fall
        l.tierPrices = .init(.init(quantity: 5, price: 0.5), .init(quantity: 10, price: 0.6), .init())
        #expect(l.errorFields == [.itemID, .color, .tierP2])
    }

    @Test func catalogGapsAloneDoNotNeedAttention() {
        let priced = BrickLink.Inventory.Row(lot: lot(price: 1), index: 0, base: nil)
        let unpriced = BrickLink.Inventory.Row(lot: lot(), index: 1, base: nil)
        let empty = BrickLink.Inventory.Row(lot: lot(quantity: 0, price: 1), index: 2, base: nil)
        #expect(priced.lot.listingProblems == [.notInCatalog])
        #expect(priced.attention(purpose: .store).isEmpty)
        #expect(unpriced.attention(purpose: .store) == .noPrice)
        #expect(unpriced.attention(purpose: .collection).isEmpty)
        #expect(empty.attention(purpose: .collection) == .noQuantity)
        let rows = [priced, unpriced, empty]
        #expect(BrickLink.LotScope.Counts(rows, purpose: .store)[.needsAttention] == 2)
        #expect(BrickLink.LotScope.Counts(rows, purpose: .collection)[.needsAttention] == 1)
    }

    @Test func differencesUseTheUploadAllowList() {
        let original = lot(quantity: 2, price: 1)
        var edited = original
        edited.markerText = "check"
        edited.status = .extra
        edited.customWeight = 3
        edited.reserved = "someone"
        #expect(!BrickLink.Inventory.isChanged(edited, base: original))

        edited.have = 1
        var row = BrickLink.Inventory.Row(lot: edited, index: 0, base: original)
        #expect(row.differenceFields == [.have])
        #expect(!row.isChanged) // have isn't uploaded

        edited.price = 1 + 1e-15 // noise
        edited.tierPrices[2] = .init(quantity: 5, price: 0)
        edited.subCondition = .sealed
        row = BrickLink.Inventory.Row(lot: edited, index: 0, base: original)
        #expect(row.differenceFields == [.have, .tierQ3, .condition])
        #expect(row.isChanged && !row.isChanged(.tierP3))
        #expect(row.baseRow?.lot.subCondition == BrickLink.SubCondition.none)
    }

    @Test func contentIgnoresIdentityAndNoise() {
        let a = lot(price: 0.1 + 0.2)
        var b = a.duplicated()
        b.price = 0.3
        b.alternate = true
        #expect(a.content == b.content && a.id != b.id)
        b.lotID = 7
        #expect(a.content != b.content)
    }

    @Test func totalWeight() {
        var l = lot(quantity: -4)
        l.totalWeight = 10
        #expect(l.customWeight == 2.5)
        l.quantity = 0
        l.totalWeight = 3
        #expect(l.customWeight == 3)
        l.totalWeight = -1
        #expect(!l.hasCustomWeight)
    }

    @Test func statistics() {
        var a = lot(quantity: 10, price: 1)
        a.tierPrices = .init(.init(quantity: 5, price: 0.8), .init(quantity: 20, price: 0.5), .init())
        a.sale = 10
        a.cost = 0.25
        a.customWeight = 2
        var b = lot(quantity: 2, price: 3)
        b.status = .exclude
        let stats = BrickLink.Inventory.Statistics(lots: [a, b])
        #expect(stats.lots == 1 && stats.items == 10)
        #expect(stats.value == 10 && abs(stats.lowestValue - 7.2) < 1e-9) // 0.8 (tier 1 reached) less 10%
        #expect(stats.cost == 2.5 && stats.weight == 20 && stats.lotsWithoutWeight == 0)
        #expect(stats.lotsNeedingAttention == 0 && stats.incompleteLots == 1 && stats.changedLots == 0)
        let all = BrickLink.Inventory.Statistics(lots: [a, b], includesExcluded: true)
        #expect(all.lots == 2 && all.lotsWithoutWeight == 1 && all.weight == 20)

        var inventory = BrickLink.Inventory(lots: [a, b])
        inventory.lots[0].price = 2
        inventory.lots[1].status = .include
        #expect(inventory.statistics.changedLots == 1 && inventory.statistics.lots == 2)
    }
}

@Suite struct InventoryEditHelperTests {
    @Test func subtractDrainsFullestLotsFirst() throws {
        let small = lot(quantity: 2)
        let big = lot(quantity: 5)
        var inventory = BrickLink.Inventory(lots: [small, big, lot(color: 9, quantity: 4)])
        var result = try inventory.apply(.subtract(lots: [lot(quantity: 6)]))
        #expect(inventory.lots.map(\.quantity) == [1, 0, 4])
        #expect(result.changedLots == 2 && result.insertedLots.isEmpty)

        result = try inventory.apply(.subtract(lots: [lot(quantity: 3), lot("3002", quantity: 2), lot(quantity: 0)]))
        #expect(inventory.lots.map(\.quantity) == [-2, 0, 4, -2]) // the shortfall lands on the first match
        #expect(result.insertedLots == [inventory.lots[3].id] && inventory.lots[3].itemID == "3002")
    }

    @Test func consolidateGroupsAndDestinations() throws {
        let a = lot(quantity: 1), b = lot(quantity: 5), other = lot(color: 2), c = lot(quantity: 2)
        let base = BrickLink.Inventory(lots: [a, b, other, c])
        let order = [c.id, a.id, b.id, other.id, c.id]
        #expect(base.consolidationGroups(order) == [[c.id, a.id, b.id]])

        var inventory = base
        try inventory.apply(.consolidate(lots: order, into: .firstGiven, policy: .init()))
        #expect(inventory.lots.map(\.id) == [other.id, c.id] && inventory.lots[1].quantity == 8)

        inventory = base
        try inventory.apply(.consolidate(lots: order, into: .largestQuantity, policy: .init(), keepEmptyLots: true))
        #expect(inventory.lots.map(\.quantity) == [0, 8, 1, 0])

        inventory = base
        try inventory.apply(.consolidate(lots: order, into: .earliestInInventory, policy: .init()))
        #expect(inventory.lots.map(\.id) == [a.id, other.id])
    }

    @Test func roundingAndSpreadingCosts() throws {
        var x = lot(quantity: 2, price: 1.005)
        x.cost = 0.125
        var y = lot(quantity: 1, price: 2)
        y.cost = -0
        var inventory = BrickLink.Inventory(lots: [x, y, lot(quantity: 0, price: 9)])
        let ids = Set(inventory.lots.map(\.id))
        try inventory.apply(.modify(field: .cost, operation: .round(to: .minorUnit), lots: ids))
        #expect(inventory.lots[0].cost == 0.13)

        try inventory.apply(.spreadCost(amount: 8, lots: ids))
        // Totals 2.01 and 2: shares of 8 by total price, as unit costs.
        #expect(abs(inventory.lots[0].cost * 2 + inventory.lots[1].cost - 8) < 1e-9)
        #expect(abs(inventory.lots[1].cost - 8 * 2 / 4.01) < 1e-9)
        #expect(inventory.lots[2].cost == 0)
        #expect(try inventory.apply(.spreadCost(amount: 8, lots: ids, share: .weight)).isEmpty) // no weights
    }
}
