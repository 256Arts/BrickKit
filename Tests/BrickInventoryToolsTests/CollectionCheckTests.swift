import BrickCore
import BrickInventoryTools
import Testing

struct CollectionCheckTests {
    private func part(_ quantity: Int, color: UInt32 = 5, location: String = "", have: Int = 0) -> BrickLink.Lot {
        var lot = BrickLink.Lot(reference: .unresolved(.init(itemTypeID: "P", itemID: "3001", colorID: color)))
        lot.quantity = quantity
        lot.remarks = location
        lot.have = have
        return lot
    }

    @Test func shortagesAcrossLocationsAfterHave() {
        var first = part(3, location: "  A10, bin 3 ")
        first.collectionCondition = nil
        var second = part(2, location: "A2")
        second.collectionCondition = .used
        var excluded = part(20, location: "A1")
        excluded.status = .exclude
        let stock = [first, second, part(1), excluded, part(0), part(-1), part(9, color: 11)]
        let build = [part(3, have: 1), part(8, have: 1), part(1, have: 3), excluded]
        let check = BrickLink.CollectionCheck(build: build, collection: stock)

        #expect(check.locations.map(\.name) == ["A2", "A10, bin 3", ""])
        let picks = check.locations.flatMap(\.picks)
        #expect(picks.map(\.quantity) == [2, 3, 1])
        #expect(picks.map(\.lot.collectionCondition) == [.used, nil, .new])
        #expect(check.pickCount == 6)
        #expect(check.missingCount == 3)
        #expect(check.missing.map(\.lot.id) == [build[1].id])
        #expect(check.missing.map(\.quantity) == [3])
    }

    @Test func exactBeforeAnyUsesEachLoosePartOnce() throws {
        let item = try #require(LotReferenceTests.catalog.item(typeID: "P", id: "3001"))
        var any = BrickLink.Lot(reference: .resolved(item, .any))
        any.quantity = 4
        let stock = [part(3), part(2, color: 11), any]
        let check = BrickLink.CollectionCheck(build: [any, part(2)], collection: stock)
        #expect(check.locations.count == 1)
        #expect(check.locations.first?.picks.map(\.quantity) == [3, 2])
        #expect(check.missing.map(\.id) == [any.id])
        #expect(check.missingCount == 1)
    }

    @Test func onlyPicksWhatIsStillNeeded() {
        let check = BrickLink.CollectionCheck(build: [part(8, have: 6)], collection: [part(10)])
        #expect(check.locations.first?.picks.first?.quantity == 2)
        #expect(check.locations.first?.picks.first?.lot.quantity == 10)
        #expect(check.missing.isEmpty)
        let complete = BrickLink.CollectionCheck(build: [part(2, have: 2)], collection: [part(5)])
        #expect(complete.locations.isEmpty && complete.missing.isEmpty)
    }
}
