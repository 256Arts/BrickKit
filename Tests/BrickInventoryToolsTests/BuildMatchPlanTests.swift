import BrickCore
import BrickInventoryTools
import Testing

struct BuildMatchPlanTests {
    private func lot(_ id: String = "3001", type: Character = "P", color: UInt32 = 5,
                     quantity: Int = 1, have: Int = 0, excluded: Bool = false) -> BrickLink.Lot {
        var lot = BrickLink.Lot(reference: .unresolved(.init(itemTypeID: type, itemID: id, colorID: color)))
        lot.quantity = quantity
        lot.have = have
        if excluded { lot.status = .exclude }
        return lot
    }

    @Test func closestByFractionThenStableTies() {
        let builds = [[lot()], [lot(quantity: 10, have: 8)], [lot(quantity: 5, have: 4)], [lot(have: 2)]]
        let plan = BrickLink.BuildMatchPlan(order: [lot(quantity: 3)], builds: builds)
        #expect(plan.allocations.map(\.buildIndex) == [1, 2])
        #expect(plan.allocations.map(\.quantity) == [2, 1])
        #expect(plan.leftovers.isEmpty)
    }

    @Test func partialOrderRowsAndOversupplyRetainIdentity() {
        var used = lot(quantity: 4, have: 4)
        used.condition = .used
        used.remarks = "Received"
        let builds = [[lot(quantity: 5, have: 2), lot()]]
        let plan = BrickLink.BuildMatchPlan(order: [lot(quantity: 2), used], builds: builds)
        #expect(plan.allocations.map(\.orderIndex) == [0, 1, 1])
        #expect(plan.allocations.map(\.lotIndex) == [0, 0, 1])
        #expect(plan.allocations.map(\.quantity) == [2, 1, 1])
        used.quantity = 2
        used.have = 2
        #expect(plan.leftovers == [used])
    }

    @Test func excludesInvalidQuantitiesAndWrongIdentitiesButMatchesMinifigures() {
        let order = [lot(color: 11), lot("3002"), lot(type: "S"), lot(type: "M", color: 0),
                     lot(excluded: true), lot(quantity: -1), lot(quantity: 0), lot(), lot("")]
        let builds = [[lot(excluded: true), lot(quantity: -1), lot(have: 2), lot(type: "M", color: .max), lot(type: "S"), lot("")]]
        let plan = BrickLink.BuildMatchPlan(order: order, builds: builds)
        #expect(plan.allocations.map(\.orderIndex) == [3])
        #expect(plan.allocations.map(\.lotIndex) == [3])
        #expect(plan.leftovers == [order[0], order[1], order[2], order[7], order[8]])
    }

    @Test func exactBeforeAnyAndNoDoubleCounting() throws {
        let item = try #require(LotReferenceTests.catalog.item(typeID: "P", id: "3001"))
        var any = BrickLink.Lot(reference: .resolved(item, .any))
        any.quantity = 2
        let plan = BrickLink.BuildMatchPlan(order: [lot(), lot(color: 11)], builds: [[any, lot()], [lot(color: 11)]])
        #expect(plan.allocations.map(\.lotIndex) == [1, 0])
        #expect(plan.allocations.map(\.orderIndex) == [0, 1])
        #expect(plan.allocations.map(\.buildIndex) == [0, 0])
        #expect(plan.leftovers.isEmpty)
    }
}
