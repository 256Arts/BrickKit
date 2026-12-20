import Foundation
import Testing
@testable import BrickCore
@testable import BrickInventoryTools

private func lot(_ id: String = "3001", color: UInt32 = 1, quantity: Int = 1, price: Double = 0,
                 remarks: String = "") -> BrickLink.Lot {
    var lot = BrickLink.Lot(reference: .unresolved(.init(itemTypeID: "P", itemID: id, colorID: color)))
    lot.quantity = quantity
    lot.price = price
    lot.remarks = remarks
    return lot
}

@Suite struct MatchKeyTests {
    @Test func sameStock() {
        #expect(lot().isSameStock(as: lot(quantity: 5, price: 3, remarks: "A01")))
        #expect(!lot().isSameStock(as: lot(color: 2)))
        #expect(!lot().isSameStock(as: lot("3002")))
        var used = lot()
        used.condition = .used
        #expect(!lot().isSameStock(as: used))
        // Status is part of what a lot is: combining never moves items between counted, extra and excluded.
        for status in [BrickLink.Status.extra, .exclude] {
            var other = lot()
            other.status = status
            #expect(!lot().isSameStock(as: other))
        }
        var alternate = lot()
        alternate.alternate = true
        #expect(!lot().isSameStock(as: alternate))
        let one = lot()
        #expect(!one.isSameStock(as: one))
        #expect(BrickLink.Lot().matchKey == nil) // names no item
    }

    @Test func tallyKeepsFirstSeenOrder() {
        let tally = BrickLink.Tally([lot("3002", quantity: 2), lot(quantity: 1), lot("3002", quantity: 3)])
        #expect(tally.map(\.count) == [5, 1])
        #expect(tally.keys.map(\.itemID) == ["3002", "3001"])
        let lots = tally.makeLots(in: nil)
        #expect(lots.map(\.quantity) == [5, 1] && lots.allSatisfy(\.isIncomplete) && lots[0].colorID == 1)
    }
}

@Suite struct MergePolicyTests {
    @Test func modesFollowTheFieldKind() {
        #expect(BrickLink.MergePolicy.kind(of: .price) == .amount)
        #expect(BrickLink.MergePolicy.kind(of: .weight) == .amount)
        #expect(BrickLink.MergePolicy.kind(of: .bulk) == .count)
        #expect(BrickLink.MergePolicy.kind(of: .remarks) == .tags)
        #expect(BrickLink.MergePolicy.kind(of: .reserved) == .text)
        #expect(BrickLink.MergePolicy.kind(of: .retain) == .flag)
        #expect(BrickLink.MergePolicy.kind(of: .stockroom) == .choice)
        #expect(BrickLink.MergePolicy.kind(of: .marker) == .choice)
        #expect(BrickLink.MergePolicy.kind(of: .dateAdded) == .date)
        // Counts are added by the edit; key fields and identity aren't merged.
        for field in [BrickLink.LotField.quantity, .have, .condition, .color, .status, .lotID, .total] {
            #expect(BrickLink.MergePolicy.supportedModes(for: field).isEmpty)
        }
        #expect(BrickLink.MergeMode.lowest.title(for: .date) == "Earliest")
    }

    @Test func unsupportedChoicesAreDropped() {
        #expect(BrickLink.MergePolicy([.price: .combine, .cost: .replace, .remarks: .keep]).modes == [.cost: .replace])
        var policy = BrickLink.MergePolicy(everyField: .average)
        #expect(Set(policy.modes.keys) == [.price, .cost, .tierP1, .tierP2, .tierP3, .weight])
        policy[.price] = .keep
        #expect(policy.modes[.price] == nil)
        let combining = BrickLink.MergePolicy.combining
        #expect(combining[.price] == .average && combining[.remarks] == .combine && combining[.retain] == .replace)
        #expect(combining[.bulk] == .fillEmpty)
    }

    @Test func mergesFieldByField() {
        var target = lot(quantity: 3, price: 1, remarks: "A01")
        var policy = BrickLink.MergePolicy([.price: .average, .remarks: .combine])
        let merged = target.merge(lot(quantity: 1, price: 5, remarks: "B02, a01"), policy: policy)
        #expect(merged)
        #expect(target.price == 2) // weighted by quantity
        #expect(target.remarks == "A01, B02")
        #expect(target.quantity == 3) // quantities are the edit's job

        policy.rounding = .minorUnit
        var rounded = lot(quantity: 2, price: 1)
        rounded.merge(lot(quantity: 1, price: 0.5), policy: policy)
        #expect(rounded.price == 0.83)

        // Empty values carry no information.
        var priced = lot(price: 2, remarks: "A01")
        let replaced = priced.merge(lot(), policy: .init(everyField: .replace))
        let averaged = priced.merge(lot(quantity: 50, price: 0), policy: .init([.price: .average]))
        #expect(!replaced && !averaged)
        var empty = lot(price: 0, remarks: "A01")
        empty.merge(lot(price: 3, remarks: "B02"), policy: .init(everyField: .fillEmpty))
        #expect(empty.price == 3 && empty.remarks == "A01")
    }

    @Test func extremesDatesFlagsAndChoices() {
        var a = lot(price: 2), b = lot(price: 3)
        a.bulkQuantity = 5
        a.dateAdded = Date(timeIntervalSince1970: 100)
        b.dateAdded = Date(timeIntervalSince1970: 50)
        b.retain = true
        b.stockroom = .b
        b.markerText = "check"
        var low = a
        low.merge(b, policy: .init([.price: .lowest, .bulk: .highest, .dateAdded: .lowest, .retain: .replace,
                                    .stockroom: .fillEmpty, .marker: .replace]))
        #expect(low.price == 2 && low.bulkQuantity == 5 && low.dateAdded == b.dateAdded)
        #expect(low.retain && low.stockroom == .b && low.markerText == "check")
        var kept = b
        kept.merge(a, policy: .init([.retain: .replace, .stockroom: .replace]))
        #expect(kept.retain && kept.stockroom == .b) // off and none are empty
    }
}

@Suite struct TagTests {
    @Test func removesStandaloneTags() {
        #expect(BrickLink.Lot.removeTag("A01", from: "A01, B02") == "B02")
        #expect(BrickLink.Lot.removeTag("B02", from: "A01, B02, C03") == "A01, C03")
        #expect(BrickLink.Lot.removeTag("sal", from: "for sale") == "for sale")
        #expect(BrickLink.Lot.removeTag("box", from: "box  sealed box") == "sealed")
    }

    @Test func addsMissingTagsOnly() {
        #expect(BrickLink.Lot.mergeTags("B02, A01", into: "A01") == "A01, B02")
        #expect(BrickLink.Lot.mergeTags("a01", into: "A01") == nil)
        #expect(BrickLink.Lot.mergeTags("A01", into: "") == "A01")
    }

    @Test func locations() {
        var l = lot(remarks: "A01, B02")
        #expect(l.locations() == ["A01", "B02"])
        var changed = l.renameLocation("B02", to: "C03")
        #expect(changed && l.remarks == "A01, C03")
        changed = l.renameLocation("Z9", to: "C03")
        #expect(!changed)
        changed = l.moveLocation(from: "A01", to: "D04")
        #expect(changed && l.remarks == "D04, C03")
        changed = l.moveLocation(from: nil, to: "D04")
        #expect(changed && l.remarks == "D04")
        changed = l.moveLocation(from: nil, to: "D04")
        #expect(!changed)
    }

    @Test func renameMergesDuplicates() {
        var l = lot(remarks: "A01, B02")
        #expect(l.renameLocation("A01", to: "B02") && l.remarks == "B02")
    }

    @Test func customSeparator() {
        var l = lot(remarks: "A01 | B02")
        #expect(l.locations(separator: " | ") == ["A01", "B02"])
        #expect(l.moveLocation(from: "A01", to: "C,3", separator: " | ") && l.remarks == "C,3 | B02")
        #expect(BrickLink.Lot.mergeTags("D04", into: "C,3", separator: " | ") == "C,3 | D04")
        #expect(BrickLink.Lot.removeTag("B02", from: "A01 | B02 | C03", separator: " | ") == "A01 | C03")
        #expect(BrickLink.Lot.tags(in: "a b  c", separator: " ") == ["a", "b", "c"])
    }
}

@Suite struct CollectionLocationTests {
    @Test func splitPreservesTotalsAndRoundTripsThroughBSX() throws {
        var source = lot(quantity: 10, price: 1.25, remarks: "A, B")
        source.have = 6
        source.lotID = 123
        source.cost = 0.5
        source.customWeight = 1.5
        source.comments = "Keep & sort"
        source.condition = .any
        var inventory = BrickLink.Inventory(lots: [source])
        inventory.purpose = .collection
        let totals = inventory.statistics
        let result = try inventory.apply(.moveToLocation(lots: [source.id], to: "  C | D  ", quantity: 4))
        #expect(result.changedLots == 2)
        #expect(inventory.lots.map(\.id) == [source.id] + result.insertedLots)
        #expect(inventory.lots.map(\.lotID) == [123, 0])
        #expect(inventory.differenceBase == [source.id: source])
        #expect(inventory.addedLots.map(\.id) == result.insertedLots)

        let reopened = try BrickLink.Inventory(bsx: inventory.bsxData(changelogID: 0), catalog: nil)
        for copy in [inventory, reopened] {
            #expect(copy.recordedPurpose == .collection)
            #expect(copy.lots.map(\.quantity) == [6, 4])
            #expect(copy.lots.map(\.have) == [2, 4])
            #expect(copy.lots.map(\.remarks) == ["A, B", "C | D"])
            #expect(copy.lots.flatMap { $0.locations(for: .collection, separator: " | ") } == ["A, B", "C | D"])
            #expect(copy.lots.allSatisfy { $0.condition == .any && $0.comments == source.comments })
            #expect(copy.statistics.items == totals.items)
            #expect(copy.statistics.cost == totals.cost)
            #expect(copy.statistics.value == totals.value)
            #expect(copy.statistics.weight == totals.weight)
        }
    }

    @Test func wholeAndBatchMovesKeepIdentitiesAndNeverMerge() throws {
        let a = lot(quantity: 2, remarks: "A"), b = lot(quantity: 3, remarks: "B")
        var inventory = BrickLink.Inventory(lots: [a, b])
        #expect(try inventory.apply(.moveToLocation(lots: [a.id], to: " A ", quantity: 1)).isEmpty)
        try inventory.apply(.moveToLocation(lots: [a.id], to: "B", quantity: 2))
        #expect(inventory.lots.map(\.collectionLocation) == ["B", "B"])
        try inventory.apply(.moveToLocation(lots: [a.id, b.id], to: ""))
        #expect(inventory.lots.map(\.id) == [a.id, b.id])
        #expect(inventory.lots.map(\.quantity) == [2, 3])
        #expect(inventory.lots.allSatisfy { $0.locations(for: .collection).isEmpty })
    }

    @Test func invalidMovesAreAtomic() {
        let a = lot(quantity: 3), b = lot(quantity: 3)
        var inventory = BrickLink.Inventory(lots: [a, b])
        for quantity in [-1, 0, 4] {
            #expect(throws: BrickLink.InventoryEditError.invalidMoveQuantity) {
                try inventory.apply(.moveToLocation(lots: [a.id], to: "A", quantity: quantity))
            }
        }
        #expect(throws: BrickLink.InventoryEditError.invalidMoveQuantity) {
            try inventory.apply(.moveToLocation(lots: [a.id, b.id], to: "A", quantity: 2))
        }
        #expect(throws: BrickLink.InventoryEditError.invalidLocationMove) {
            try inventory.apply(.moveToLocation(lots: [a.id, UUID()], to: "A"))
        }
        #expect(inventory.lots == [a, b])
    }

    @Test func consolidationAndAddRespectLocationAndCondition() throws {
        let a = lot(remarks: "A, B"), same = lot(remarks: " A, B "), b = lot(remarks: "B")
        var unknown = lot(remarks: "B")
        unknown.condition = .any
        var inventory = BrickLink.Inventory(lots: [a, b, same, unknown])
        let ids = inventory.lots.map(\.id)
        #expect(inventory.consolidationGroups(ids) == [[a.id, same.id]])
        try inventory.apply(.consolidate(lots: ids, into: .firstGiven, policy: .combining))
        #expect(inventory.lots.map(\.quantity) == [2, 1, 1])
        try inventory.apply(.add(lots: [b, lot(), lot(remarks: "A"), lot()], consolidatingWith: .combining))
        #expect(inventory.lots.map(\.quantity) == [2, 2, 1, 2, 1])
        #expect(inventory.lots.map(\.remarks) == ["A, B", "B", "B", "", "A"])
    }

    @Test func unmatchedImportsNeverConsolidate() throws {
        let local = lot(remarks: "A")
        var external = local.duplicated()
        var raw = local.reference.raw
        raw.sourceCatalog = "Other catalog"
        external.reference = .unresolved(raw)
        #expect(external.matchKey == nil)
        var inventory = BrickLink.Inventory(lots: [local])
        try inventory.apply(.add(lots: [external, external], consolidatingWith: .combining))
        #expect(inventory.lots.map(\.quantity) == [1, 1, 1])
        #expect(inventory.consolidationGroups(inventory.lots.map(\.id)).isEmpty)
    }

    @Test func storeKeepsMultiLocationBehavior() throws {
        let a = lot(remarks: "A, B"), b = lot(remarks: "C")
        var store = BrickLink.Inventory(lots: [a, b])
        store.purpose = .store
        #expect(throws: BrickLink.InventoryEditError.invalidLocationMove) {
            try store.apply(.moveToLocation(lots: [a.id], to: "D"))
        }
        try store.apply(.consolidate(lots: [a.id, b.id], into: .firstGiven, policy: .combining))
        try store.apply(.add(lots: [lot(remarks: "D")], consolidatingWith: .combining))
        #expect(store.lots.map(\.quantity) == [3])
        #expect(store.lots[0].locations(for: .store) == ["A", "B", "C", "D"])
    }
}

@Suite struct CombiningEditTests {
    @Test func addConsolidatesIntoTheLastMatch() throws {
        let a = lot(quantity: 2, price: 1), b = lot(quantity: 3, price: 1)
        var inventory = BrickLink.Inventory(lots: [a, lot("3002"), b])
        let result = try inventory.apply(.add(lots: [lot(quantity: 4, price: 4), lot("3003", quantity: 1)],
                                              consolidatingWith: .init([.price: .average])))
        #expect(inventory.lots.map(\.quantity) == [2, 1, 7, 1])
        #expect(abs(inventory.lots[2].price - (3.0 + 16) / 7) < 1e-12)
        #expect(result.changedLots == 2 && result.insertedLots == [inventory.lots[3].id])
        #expect(inventory.lots[3].dateAdded != nil)

        try inventory.apply(.add(lots: [lot(quantity: 1)]))
        #expect(inventory.lots.count == 5) // without a policy lots are appended
    }

    @Test func consolidateToPickedLotsAndAddsHave() throws {
        var a = lot(quantity: 1), b = lot(quantity: 5)
        a.have = 1
        b.have = 2
        var inventory = BrickLink.Inventory(lots: [a, b])
        let untouched = try inventory.apply(.consolidate(lots: [a.id, b.id], into: .picked(lots: []), policy: .init()))
        #expect(untouched.isEmpty)
        try inventory.apply(.consolidate(lots: [a.id, b.id], into: .picked(lots: [b.id]), policy: .init()))
        #expect(inventory.lots.map(\.id) == [b.id] && inventory.lots[0].quantity == 6 && inventory.lots[0].have == 3)
    }

    @Test func copyFieldsLeavesQuantities() throws {
        let target = lot(quantity: 2), other = lot("3002", quantity: 1)
        var inventory = BrickLink.Inventory(lots: [target, other])
        let result = try inventory.apply(.copyFields(from: [lot(quantity: 9, price: 4, remarks: "A01")],
                                                     policy: .init([.price: .replace, .remarks: .fillEmpty])))
        #expect(inventory.lots[0].price == 4 && inventory.lots[0].remarks == "A01" && inventory.lots[0].quantity == 2)
        #expect(result.changedLots == 1 && result.skippedLots == 1)
    }

    @Test func copyFieldsMergesEveryMatchingSource() throws {
        var inventory = BrickLink.Inventory(lots: [lot(quantity: 2, price: 1)])
        try inventory.apply(.copyFields(from: [lot(price: 3, remarks: "A01"), lot(price: 2, remarks: "B02")],
                                        policy: .init([.price: .highest, .remarks: .combine])))
        #expect(inventory.lots[0].price == 3 && inventory.lots[0].remarks == "A01, B02")
    }

    @Test func extraAndIncludedLotsDontCombine() throws {
        var extra = lot(quantity: 1)
        extra.status = .extra
        var inventory = BrickLink.Inventory(lots: [lot(quantity: 2)])
        try inventory.apply(.add(lots: [extra], consolidatingWith: .combining))
        #expect(inventory.lots.map(\.quantity) == [2, 1] && inventory.lots.map(\.status) == [.include, .extra])
    }

    @Test func subtractOnlyTouchesTheSameStock() throws {
        var extra = lot(quantity: 5)
        extra.status = .extra
        var inventory = BrickLink.Inventory(lots: [extra, lot(quantity: 2)])
        try inventory.apply(.subtract(lots: [lot(quantity: 3)]))
        #expect(inventory.lots.map(\.quantity) == [5, -1])
    }
}
