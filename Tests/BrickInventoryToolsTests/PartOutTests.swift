import BrickCore
@testable import BrickInventoryTools
import Foundation
import Testing

@Suite struct PartOutTests {
    /// Colors 0 (N/A), 5 Red, 11 Black. Parts: 3001 brick, 3626 head, 973 torso; minifig `fig001` (head, torso,
    /// and a colorless-listed torso that takes the parent's color); sub-set `sub-1` (2 red bricks); set `100-1` with
    /// bricks, an extra, a counterpart, an alternate, the minifig and the sub-set; instructions and box for `100-1`.
    static let catalog: BrickLink.Catalog = {
        var w = CatalogWriter(generationDate: Date(timeIntervalSince1970: 1_800_000_000))
        w.colors = [
            BrickLink.Color(id: 0, name: "(Not Applicable)", rgb: nil, type: []),
            BrickLink.Color(id: 5, name: "Red", rgb: nil, type: .solid),
            BrickLink.Color(id: 11, name: "Black", rgb: nil, type: .solid),
        ]
        w.categories = [BrickLink.Category(id: 1, name: "Misc")]
        func type(_ code: Character, colors: Bool, inventories: Bool) -> BrickLink.ItemType {
            BrickLink.ItemType(code: UInt8(ascii: code.unicodeScalars.first!), name: String(code), hasInventories: inventories,
                               hasColors: colors, hasWeight: true, hasSubConditions: false, categoryIndexes: [0])
        }
        // Item types: 0 I, 1 M, 2 O, 3 P, 4 S. Items must be appended sorted by (type, id).
        w.itemTypes = [type("I", colors: false, inventories: true), type("M", colors: false, inventories: true),
                       type("O", colors: false, inventories: false), type("P", colors: true, inventories: true),
                       type("S", colors: false, inventories: true)]
        // Indexes: 0 I100-1, 1 Mfig001, 2 O100-1, 3 P3001, 4 P3626, 5 P973, 6 P973asm, 7 S100-1, 8 Ssub-1
        // Instructions with an inventory (a bonus brick), so they can be parted out themselves.
        try! w.append(BrickLink.CatalogItem(id: "100-1", name: "Instructions", itemTypeIndex: 0, categoryIndexes: [0],
                                            consistsOf: [.init(quantity: 1, itemIndex: 3, colorIndex: 1)]))
        try! w.append(BrickLink.CatalogItem(id: "fig001", name: "Figure", itemTypeIndex: 1, categoryIndexes: [0],
                                            consistsOf: [.init(quantity: 1, itemIndex: 4, colorIndex: 1),
                                                         .init(quantity: 1, itemIndex: 5, colorIndex: 2)]))
        try! w.append(BrickLink.CatalogItem(id: "100-1", name: "Box", itemTypeIndex: 2, categoryIndexes: [0]))
        for id in ["3001", "3626", "973"] {
            try! w.append(BrickLink.CatalogItem(id: id, name: id, itemTypeIndex: 3, categoryIndexes: [0], knownColorIndexes: [1, 2]))
        }
        // A colored assembly listing a component without a color: it takes the assembly's color.
        try! w.append(BrickLink.CatalogItem(id: "973asm", name: "Torso Assembly", itemTypeIndex: 3, categoryIndexes: [0],
                                            consistsOf: [.init(quantity: 1, itemIndex: 5, colorIndex: 0),
                                                         .init(quantity: 2, itemIndex: 3, colorIndex: 2)]))
        try! w.append(BrickLink.CatalogItem(id: "100-1", name: "Big Set", itemTypeIndex: 4, categoryIndexes: [0], consistsOf: [
            .init(quantity: 4, itemIndex: 3, colorIndex: 1),
            .init(quantity: 1, itemIndex: 3, colorIndex: 1, isExtra: true),
            .init(quantity: 1, itemIndex: 4, colorIndex: 2, isCounterPart: true),
            .init(quantity: 2, itemIndex: 3, colorIndex: 2, isAlternate: true, alternateID: 1),
            .init(quantity: 1, itemIndex: 1, colorIndex: 0),
            .init(quantity: 2, itemIndex: 8, colorIndex: 0),
        ]))
        try! w.append(BrickLink.CatalogItem(id: "sub-1", name: "Small Set", itemTypeIndex: 4, categoryIndexes: [0],
                                            consistsOf: [.init(quantity: 2, itemIndex: 3, colorIndex: 1)]))
        let url = FileManager.default.temporaryDirectory.appending(path: "PartOutTests-\(UUID()).bkct")
        try! w.write(to: url)
        return try! BrickLink.Catalog(contentsOf: url)
    }()

    var set: BrickLink.Item { Self.catalog.item(typeID: "S", id: "100-1")! }

    /// `itemID/colorID×quantity` plus a flag letter (`x` extra, `a` alternate, `c` counterpart).
    func summary(_ lots: [BrickLink.Lot]) -> [String] {
        lots.map { lot in
            let flag = lot.status == .extra ? "x" : lot.alternate ? "a" : lot.counterPart ? "c" : ""
            return "\(lot.itemID)/\(lot.colorID)×\(lot.quantity)\(flag)"
        }
    }

    @Test func offersWhatTheCatalogSupports() {
        #expect(set.partOutInclusions == Set(BrickLink.PartOutInclusion.allCases))
        let fig = Self.catalog.item(typeID: "M", id: "fig001")!
        #expect(fig.partOutInclusions.isEmpty)
        #expect(Self.catalog.item(typeID: "P", id: "3001")!.partOutInclusions.isEmpty)
    }

    @Test func plainPartOutMergesAndMarksExtras() {
        let lots = set.partOut(options: .init(quantity: 3))
        #expect(summary(lots) == ["3001/5×12", "3001/5×3x", "fig001/0×3", "sub-1/0×6"])
        #expect(lots.allSatisfy { $0.condition == .new })
        #expect(lots.filter { $0.status != .extra }.allSatisfy { $0.status == .include })
    }

    @Test func extrasCanBeCountedOrLeftOut() {
        // Counted extras share the regular parts' match key, so they land in the same lot.
        #expect(summary(set.partOut(options: .init(extraStatus: .include))) == ["3001/5×5", "fig001/0×1", "sub-1/0×2"])
        #expect(summary(set.partOut(options: .init(inclusions: []))) == ["3001/5×4", "fig001/0×1", "sub-1/0×2"])
    }

    @Test func breaksOpenNestedItemsAndAddsCompanions() {
        let options = BrickLink.PartOutOptions(condition: .used, status: .exclude,
                                               inclusions: [.minifigures, .subsets, .counterparts, .alternates, .instructions, .box])
        let lots = set.partOut(options: options)
        #expect(summary(lots) == ["3001/5×8", "3626/11×1c", "3001/11×2a", "3626/5×1", "973/11×1", "100-1/0×1", "100-1/0×1"])
        #expect(lots.map(\.itemTypeID) == ["P", "P", "P", "P", "P", "I", "O"])
        #expect(lots.allSatisfy { $0.condition == .used && $0.status == .exclude && !$0.isIncomplete })
        #expect(lots[2].alternateID == 1)
    }

    @Test func companionsNeverIncludeTheItemItself() {
        let instructions = Self.catalog.item(typeID: "I", id: "100-1")!
        #expect(instructions.partOutInclusions == [.box])
        let lots = instructions.partOut(options: .init(inclusions: [.instructions, .box]))
        #expect(summary(lots) == ["3001/5×1", "100-1/0×1"])
        #expect(lots.map(\.itemTypeID) == ["P", "O"])
    }

    @Test func walkCountsPerMatchKey() {
        let tally = set.parts(options: .init(quantity: 2, inclusions: [.extras, .subsets]))
        #expect(tally.map(\.count) == [16, 2, 2])
        #expect(tally.keys.map(\.status) == [.include, .extra, .include])
        #expect(tally.keys.map(\.itemID) == ["3001", "3001", "fig001"])
    }

    @Test func colorlessComponentsTakeTheParentColor() {
        let assembly = Self.catalog.item(typeID: "P", id: "973asm")!
        let red = Self.catalog.color(id: 5)
        #expect(summary(assembly.partOut(color: red, options: .init(quantity: 2))) == ["973/5×2", "3001/11×4"])
        #expect(summary(assembly.partOut(options: .init())) == ["973/0×1", "3001/11×2"])
    }

    @Test func partOutKeepsEachCollectionLocationButNotStoreRemarks() throws {
        var first = BrickLink.Lot(item: set, color: Self.catalog.color(id: 0))
        first.quantity = 1
        first.collectionLocation = "A, B"
        var second = first.duplicated()
        second.collectionLocation = "C"
        let edit = BrickLink.InventoryEdit.partOut(lots: [first.id, second.id], options: .init())
        var collection = BrickLink.Inventory(lots: [first, second])
        var store = collection
        store.purpose = .store
        try collection.apply(edit)
        try store.apply(edit)
        #expect(collection.lots.map(\.collectionLocation) == ["A, B", "A, B", "A, B", "A, B", "C", "C", "C", "C"])
        #expect(store.lots.count == 8 && store.lots.allSatisfy { $0.remarks.isEmpty })
    }

    @Test func nothingToPartOut() {
        #expect(Self.catalog.item(typeID: "P", id: "3001")!.partOut(options: .init()).isEmpty)
        #expect(set.partOut(options: .init(quantity: 0)).isEmpty)
        #expect(BrickLink.Inventory(partingOut: set, options: .init()).lots.count == 4)
    }
}
