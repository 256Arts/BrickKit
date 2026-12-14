import Foundation
import Testing
@testable import BrickCore

@Suite struct CatalogSupplementTests {
    let dir = FileManager.default.temporaryDirectory.appending(path: "SupplementTests-\(UUID())")

    func base() throws -> BrickLink.Catalog {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: "base-\(UUID()).bkct")
        try makeSampleWriter().write(to: url)
        return try BrickLink.Catalog(contentsOf: url)
    }

    func supplement() -> CatalogSupplement { CatalogSupplement(directory: dir.appending(path: "Supplement")) }

    let entries: [BrickLink.SupplementEntry] = [
        .init(typeID: "P", id: "3020", name: "Plate 2 x 4", weight: 1.1),
        .init(typeID: "P", id: "99999", name: "New Part", weight: 0.5, yearReleased: 2024),
        .init(typeID: "S", id: "9999-1", name: "New Set", parts: [
            .init(typeID: "P", id: "99999", colorID: 5, quantity: 3),
            .init(typeID: "P", id: "3001", colorID: 11, quantity: 1, isExtra: true),
            .init(typeID: "P", id: "unknown", colorID: 5, quantity: 1),
        ]),
    ]

    @Test func fillsWeightsAndMissingItems() throws {
        let catalog = try base(), supplement = supplement()
        supplement.attach(to: catalog)
        #expect(catalog.item(typeID: "P", id: "99999") == nil)
        try supplement.store(entries)

        #expect(catalog.item(typeID: "P", id: "3020")?.catalog === catalog) // the base wins
        #expect(abs((catalog.item(typeID: "P", id: "3020")?.weight ?? 0) - 1.1) < 0.001)
        #expect(abs((catalog.item(typeID: "P", id: "3001")?.weight ?? 0) - 2.32) < 0.001)
        let part = try #require(catalog.item(typeID: "P", id: "99999"))
        #expect(part.name == "New Part" && part.catalog !== catalog && part.yearReleased == 2024)
        #expect(abs(part.weight - 0.5) < 0.001)
    }

    @Test func derivesInventories() throws {
        let catalog = try base(), supplement = supplement()
        supplement.attach(to: catalog)
        try supplement.store(entries)
        let set = try #require(catalog.item(typeID: "S", id: "9999-1"))
        #expect(set.consistsOf.count == 2) // the part nobody knows is left out
        let (new, copied) = (set.consistsOf[0], set.consistsOf[1])
        #expect(set.catalog.items[new.itemIndex].id == "99999" && new.quantity == 3 && new.colorIndex == 1)
        #expect(set.catalog.items[copied.itemIndex].id == "3001" && copied.isExtra && copied.colorIndex == 2)
    }

    @Test func survivesRelaunchAndANewBase() throws {
        let first = try base(), supplement = supplement()
        supplement.attach(to: first)
        try supplement.store(entries)

        let again = self.supplement(), second = try base()
        again.attach(to: second)
        #expect(again.count == 3 && second.item(typeID: "P", id: "99999") != nil)
        #expect(abs((second.item(typeID: "P", id: "3020")?.weight ?? 0) - 1.1) < 0.001)

        let none = try base()
        #expect(none.item(typeID: "P", id: "99999") == nil) // an unattached catalog sees nothing
    }

    @Test func remembersMissingItemsAndSpendsABudget() throws {
        let supplement = supplement()
        let key = BrickLink.ItemKey(typeID: "P", id: "nope")
        #expect(!supplement.isMissing(key))
        try supplement.store([], missing: [key])
        #expect(supplement.isMissing(key))
        #expect(CatalogSupplement(directory: supplement.directory).isMissing(key))

        #expect(supplement.reserveCalls(3, limit: 5) && supplement.reserveCalls(2, limit: 5))
        #expect(!supplement.reserveCalls(1, limit: 5) && supplement.callsToday == 5)
        #expect(CatalogSupplement(directory: supplement.directory).callsToday == 5)
    }

    @Test func inventoryKeepsPartsWhenRefetchedWithoutThem() throws {
        let supplement = supplement()
        try supplement.store(entries)
        try supplement.store([.init(typeID: "S", id: "9999-1", name: "Renamed")])
        #expect(supplement.entry(.init(typeID: "S", id: "9999-1"))?.parts?.count == 3)
    }
}
