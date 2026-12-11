import Foundation
import Testing
@testable import BrickCore
@testable import BrickInventoryTools

private func lot(_ id: String = "3001", quantity: Int = 1, price: Double = 0) -> BrickLink.Lot {
    var lot = BrickLink.Lot(reference: .unresolved(.init(itemTypeID: "P", itemID: id, colorID: 1)))
    lot.quantity = quantity
    lot.price = price
    return lot
}

private func inventory(_ lots: BrickLink.Lot...) -> (BrickLink.Inventory, Set<BrickLink.Lot.ID>) {
    (BrickLink.Inventory(lots: lots), Set(lots.map(\.id)))
}

@Suite struct NumericOperationTests {
    @Test func operationsChangeEachLotsOwnValue() throws {
        var (inv, ids) = inventory(lot(quantity: 2, price: 1), lot(quantity: 4, price: 3))
        try inv.apply(.modify(field: .price, operation: .add(amount: 0.5), lots: ids))
        #expect(inv.lots.map(\.price) == [1.5, 3.5])
        try inv.apply(.modify(field: .price, operation: .percent(by: -10), lots: ids))
        #expect(inv.lots.map(\.price) == [1.35, 3.15])
        try inv.apply(.modify(field: .quantity, operation: .scale(by: 1.5), lots: ids))
        #expect(inv.lots.map(\.quantity) == [3, 6]) // whole-number fields round
        try inv.apply(.modify(field: .price, operation: .round(to: .minorUnit), lots: ids))
        try inv.apply(.modify(field: .cost, operation: .relative(to: .price, percent: -50), lots: ids))
        #expect(inv.lots.map(\.cost) == [0.675, 1.575])
        let unchanged = try inv.apply(.modify(field: .price, operation: .scale(by: 1), lots: ids))
        #expect(unchanged.isEmpty)
    }

    @Test func limitsAreCheckedBeforeAnyChange() throws {
        var (inv, ids) = inventory(lot(quantity: 4, price: 1), lot(quantity: 3, price: 0.2))
        let before = inv.lots
        #expect(throws: BrickLink.InventoryEditError.outOfRange(.price, lots: 1, limits: 0 ... .greatestFiniteMagnitude)) {
            try inv.apply(.modify(field: .price, operation: .add(amount: -0.5), lots: ids))
        }
        #expect(throws: BrickLink.InventoryEditError.notDivisible(.quantity, lots: 1, divisor: 2)) {
            try inv.apply(.modify(field: .quantity, operation: .divideExactly(by: 2), lots: ids))
        }
        #expect(throws: BrickLink.InventoryEditError.self) {
            try inv.apply(.modify(field: .quantity, operation: .scale(by: 3_000_000), lots: ids)) // BrickLink's lot limit
        }
        #expect(throws: BrickLink.InventoryEditError.self) { try inv.apply(.modify(field: .sale, operation: .set(to: 100), lots: ids)) }
        #expect(throws: BrickLink.InventoryEditError.invalidOperation(.round(to: .minorUnit), .quantity)) {
            try inv.apply(.modify(field: .quantity, operation: .round(to: .minorUnit), lots: ids))
        }
        #expect(throws: BrickLink.InventoryEditError.notEditable(.total)) { try inv.apply(.modify(field: .total, operation: .set(to: 1), lots: ids)) }
        #expect(inv.lots == before)
    }

    @Test func tiersAndDifferenceFields() throws {
        var tiered = lot(quantity: 10, price: 2)
        tiered.tierPrices[0] = .init(quantity: 5, price: 1.8)
        var (inv, ids) = inventory(tiered)
        let result = try inv.apply(.modify(field: .tierP2, operation: .add(amount: 1), lots: ids))
        #expect(result.skippedLots == 1 && inv.lots[0].tierPrices[1].price == 0) // unused tier left alone
        try inv.apply(.group(edits: [.modify(field: .tierP1, operation: .relative(to: .price, percent: -10), lots: ids),
                              .modify(field: .tierP2, operation: .relative(to: .price, percent: -20), lots: ids)], name: "Tiers"))
        #expect(inv.lots[0].tierPrices.map(\.price) == [1.8, 1.6, 0])

        try inv.apply(.modify(field: .quantityDiff, operation: .set(to: -3), lots: ids))
        #expect(inv.lots[0].quantity == 7)
        #expect(throws: BrickLink.InventoryEditError.self) { try inv.apply(.modify(field: .priceDiff, operation: .set(to: -5), lots: ids)) }
    }

    @Test func assignAndGroupsAreAtomic() throws {
        let a = lot(price: 1), b = lot(price: 2)
        var (inv, ids) = inventory(a, b)
        let result = try inv.apply(.assign(field: .price, values: .init([a.id: 4, UUID(): 9])))
        #expect(inv.lots.map(\.price) == [4, 2] && result.changedLots == 1)
        let before = inv.lots
        #expect(throws: BrickLink.InventoryEditError.self) {
            try inv.apply(.group(edits: [.modify(field: .price, operation: .add(amount: 1), lots: ids), .modify(field: .quantity, operation: .divideExactly(by: 0), lots: ids)], name: "x"))
        }
        #expect(inv.lots == before)
    }

    @Test func parsesTypedEntries() {
        #expect(BrickLink.NumericOperation(entry: "5", locale: .init(identifier: "en_US")) == .set(to: 5))
        #expect(BrickLink.NumericOperation(entry: "=-5") == .set(to: -5))
        #expect(BrickLink.NumericOperation(entry: "+10%") == .percent(by: 10))
        #expect(BrickLink.NumericOperation(entry: "-0.05", locale: .init(identifier: "en_US")) == .add(amount: -0.05))
        #expect(BrickLink.NumericOperation(entry: "×2") == .scale(by: 2))
        #expect(BrickLink.NumericOperation(entry: "/2") == .divideExactly(by: 2))
        #expect(BrickLink.NumericOperation(entry: "/0.5", locale: .init(identifier: "en_US")) == .scale(by: 2))
        for bad in ["", "/0", "10%", "+-2", "abc"] { #expect(BrickLink.NumericOperation(entry: bad) == nil) }
    }
}

@Suite struct LotEditTests {
    @Test func textAndValues() throws {
        var tagged = lot()
        tagged.remarks = "A01"
        var (inv, ids) = inventory(tagged, lot())
        try inv.apply(.editText(field: .remarks, operation: .add(tags: "B02, a01"), lots: ids))
        #expect(inv.lots.map(\.remarks) == ["A01, B02", "B02, a01"])
        try inv.apply(.editText(field: .remarks, operation: .remove(tag: "B02"), lots: ids))
        #expect(inv.lots.map(\.remarks) == ["A01", "a01"])
        #expect(throws: BrickLink.InventoryEditError.notEditable(.itemID)) { try inv.apply(.editText(field: .itemID, operation: .set(to: "x"), lots: ids)) }

        try inv.apply(.set(values: [.condition(to: .used), .stockroom(to: .b), .retain(to: true)], lots: ids))
        #expect(inv.lots.allSatisfy { $0.condition == .used && $0.stockroom == .b && $0.retain })
    }

    @Test func replaceInsertDuplicateRemove() throws {
        let a = lot("1"), b = lot("2")
        var (inv, _) = inventory(a, b)
        var edited = b
        edited.quantity = 9
        let replaced = try inv.apply(.replace(lots: [edited, lot("ghost")]))
        #expect(replaced.changedLots == 1 && replaced.skippedLots == 1 && inv.lots[1].quantity == 9)

        try inv.apply(.insert(lots: [lot("3")], after: a.id))
        try inv.apply(.insert(lots: [lot("0")], after: nil))
        #expect(inv.lots.map(\.itemID) == ["0", "1", "3", "2"])
        let copies = try inv.apply(.duplicate(lots: [a.id]))
        #expect(inv.lots.map(\.itemID) == ["0", "1", "1", "3", "2"] && inv.lots[2].id == copies.insertedLots.first)
        try inv.apply(.remove(lots: [a.id, b.id]))
        #expect(inv.lots.map(\.itemID) == ["0", "1", "3"])
    }

    @Test func currencyAndDifferenceBase() throws {
        var (inv, ids) = inventory(lot(price: 1.5))
        #expect(throws: BrickLink.InventoryEditError.self) { try inv.apply(.changeCurrency(to: "EUR", rate: 0)) }
        try inv.apply(.changeCurrency(to: "eur", rate: 2))
        #expect(inv.currencyCode == "EUR" && inv.lots[0].price == 3 && !inv.isChanged(inv.lots[0]))

        try inv.apply(.modify(field: .price, operation: .set(to: 4), lots: ids))
        #expect(inv.isChanged(inv.lots[0]))
        let reset = try inv.apply(.resetDifferenceBase(lots: ids))
        #expect(reset.changedInventory && !inv.isChanged(inv.lots[0]))
        #expect(try inv.apply(.resetDifferenceBase()).isEmpty)
    }

    @Test func spreadCostByQuantity() throws {
        var (inv, ids) = inventory(lot(quantity: 1), lot(quantity: 3))
        try inv.apply(.spreadCost(amount: 8, lots: ids, share: .quantity))
        #expect(inv.lots.map(\.cost) == [2, 2])
        #expect(throws: BrickLink.InventoryEditError.invalidAmount(-1)) { try inv.apply(.spreadCost(amount: -1, lots: ids)) }
    }
}

@Suite struct InventoryEditCodingTests {
    private func roundTrip(_ edit: BrickLink.InventoryEdit, catalog: BrickLink.Catalog? = nil) throws -> BrickLink.InventoryEdit {
        let data = try JSONEncoder().encode(edit)
        let decoder = JSONDecoder()
        if let catalog { decoder.userInfo[.brickLinkCatalog] = catalog }
        return try decoder.decode(BrickLink.InventoryEdit.self, from: data)
    }

    @Test func editsRoundTrip() throws {
        let id = UUID()
        var marked = lot(quantity: 3, price: 0.25)
        marked.markerColor = .init(red: 255, green: 0, blue: 0, alpha: 128)
        marked.tierPrices[0] = .init(quantity: 10, price: 0.2)
        marked.condition = .used
        marked.remarks = "A01"
        let edits: [BrickLink.InventoryEdit] = [
            .modify(field: .price, operation: .relative(to: .cost, percent: 25), lots: [id]),
            .modify(field: .quantity, operation: .divideExactly(by: 2), lots: [id]),
            .assign(field: .price, values: .init([id: 1.25])),
            .editText(field: .comments, operation: .add(tags: "new"), lots: [id]),
            .set(values: [.status(to: .extra), .markerColor(to: nil), .color(to: .any)], lots: [id]),
            .add(lots: [marked], consolidatingWith: .init([.price: .average])),
            .consolidate(lots: [id], into: .picked(lots: [id]), policy: .combining, keepEmptyLots: true),
            .partOut(lots: [id], options: .init(quantity: 2, inclusions: [.extras, .box])),
            .spreadCost(amount: 10, lots: [id], share: .weight),
            .group(edits: [.changeCurrency(to: "CAD", rate: 1.4), .resetDifferenceBase()], name: "Convert"),
        ]
        for edit in edits { #expect(try roundTrip(edit) == edit) }
    }

    @Test func readableJSON() throws {
        let id = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let json = String(decoding: try encoder.encode(BrickLink.InventoryEdit.modify(field: .price, operation: .percent(by: -10), lots: [id])), as: UTF8.self)
        #expect(json == #"{"modify":{"field":"price","lots":["00000000-0000-0000-0000-000000000001"],"operation":{"percent":{"by":-10}}}}"#)
    }

    @Test func hexColors() {
        let half = BrickLink.RGBA(red: 255, green: 0, blue: 0x0a, alpha: 0x80)
        #expect(half.hexString() == "#ff000a" && half.hexString(includingAlpha: true) == "#80ff000a")
        #expect(BrickLink.RGBA(hexString: "#80FF000A") == half && BrickLink.RGBA(hexString: "ff000a") == .init(red: 255, green: 0, blue: 10))
        #expect(BrickLink.RGBA(hexString: " #f0a") == .init(red: 255, green: 0, blue: 0xaa))
        #expect(BrickLink.RGBA(hexString: "#+0ff") == nil && BrickLink.RGBA(hexString: "#12345") == nil)
    }

    @Test func partialLotsAndCatalogReferences() throws {
        let catalog = PartOutTests.catalog
        let decoder = JSONDecoder()
        decoder.userInfo[.brickLinkCatalog] = catalog
        let json = #"{"add":{"lots":[{"itemType":"P","itemID":"3001","color":5,"quantity":2},{"itemType":"P","itemID":"3001","color":"any"}]}}"#
        let edit = try decoder.decode(BrickLink.InventoryEdit.self, from: Data(json.utf8))
        guard case let .add(lots, nil) = edit else { Issue.record("decoded \(edit)"); return }
        #expect(lots[0].item?.id == "3001" && lots[0].color?.id == 5 && lots[0].quantity == 2 && lots[0].bulkQuantity == 1)
        #expect(lots[1].colorChoice == .any)

        let red = catalog.color(id: 5)!, item = catalog.item(typeID: "P", id: "3001")!
        let typed = BrickLink.InventoryEdit.set(values: [.item(to: item), .color(to: .color(red))], lots: [])
        #expect(try roundTrip(typed, catalog: catalog) == typed)
        #expect(throws: DecodingError.self) { try roundTrip(typed) } // items need a catalog
        // Without a catalog lots stay unresolved but keep their ids.
        let unresolved = try JSONDecoder().decode(BrickLink.Lot.self, from: Data(#"{"itemType":"P","itemID":"3001","color":5}"#.utf8))
        #expect(unresolved.isIncomplete && unresolved.itemID == "3001" && unresolved.colorID == 5)
    }
}
