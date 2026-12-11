import Foundation
import Testing
@testable import BrickCore
@testable import BrickInventoryTools

/// A small catalog and lots that use every lot field, shared by the file format tests.
enum FormatFixtures {
    static func catalog(_ workarounds: BrickLink.XMLWorkarounds = .all) -> BrickLink.Catalog {
        var w = CatalogWriter(generationDate: Date(timeIntervalSince1970: 1_800_000_000))
        w.xmlWorkarounds = workarounds
        w.latestChangelogID = 77
        w.colors = [
            BrickLink.Color(id: 0, name: "(Not Applicable)", rgb: nil, type: []),
            BrickLink.Color(id: 5, name: "Red", rgb: BrickLink.RGBA(red: 200, green: 0, blue: 0), type: .solid),
            BrickLink.Color(id: 11, name: "Black", rgb: BrickLink.RGBA(red: 0, green: 0, blue: 0), type: .solid),
        ]
        w.categories = [BrickLink.Category(id: 1, name: "Brick"), BrickLink.Category(id: 65, name: "Star Wars")]
        w.itemTypes = [
            BrickLink.ItemType(code: UInt8(ascii: "M"), name: "Minifigure", hasInventories: true, hasColors: false, hasWeight: true,
                               hasSubConditions: false, categoryIndexes: [1]),
            BrickLink.ItemType(code: UInt8(ascii: "P"), name: "Part", hasInventories: false, hasColors: true, hasWeight: true,
                               hasSubConditions: false, categoryIndexes: [0]),
            BrickLink.ItemType(code: UInt8(ascii: "S"), name: "Set", hasInventories: true, hasColors: false, hasWeight: true,
                               hasSubConditions: true, categoryIndexes: [0, 1]),
        ]
        try! w.append(BrickLink.CatalogItem(id: "sw0001", name: "Battle Droid", itemTypeIndex: 0, categoryIndexes: [1]))
        try! w.append(BrickLink.CatalogItem(id: "3001", name: "Brick 2 x 4", itemTypeIndex: 1, weight: 2.32, categoryIndexes: [0],
                                            knownColorIndexes: [1, 2], pccs: [BrickLink.PCC(code: 300121, colorIndex: 1)]))
        try! w.append(BrickLink.CatalogItem(id: "6020-1", name: "Magic Shop", itemTypeIndex: 2, weight: 300, categoryIndexes: [0]))
        let url = FileManager.default.temporaryDirectory.appending(path: "FormatFixtures-\(UUID()).bkct")
        try! w.write(to: url)
        return try! BrickLink.Catalog(contentsOf: url)
    }

    /// A store lot with everything set, a used incomplete set, an excluded sealed minifigure, an any-color wanted
    /// lot, an unresolved lot and one with almost nothing.
    static func lots(_ c: BrickLink.Catalog) -> [BrickLink.Lot] {
        let brick = c.item(typeID: "P", id: "3001")!, set = c.item(typeID: "S", id: "6020-1")!, fig = c.item(typeID: "M", id: "sw0001")!
        let red = c.color(id: 5)!, none = c.color(id: 0)!
        var a = BrickLink.Lot(item: brick, color: red)
        a.quantity = 12; a.price = 0.1; a.cost = 0.0525; a.bulkQuantity = 5; a.sale = 15
        a.tierPrices = .init(.init(quantity: 10, price: 0.09), .init(quantity: 50, price: 0.085), .init(quantity: 100, price: 0.08))
        a.comments = "Nice & <clean> \"bricks\""; a.remarks = "Bin A&B <1>"; a.retain = true; a.stockroom = .b
        a.reserved = "buyer1"; a.lotID = 123456; a.markerText = "check"; a.markerColor = .init(red: 255, green: 128, blue: 0)
        a.dateAdded = Date(timeIntervalSince1970: 1_700_000_000); a.dateLastSold = Date(timeIntervalSince1970: 1_710_000_123.5)
        a.customWeight = 2.5; a.have = 3
        var b = BrickLink.Lot(item: set, color: none)
        b.condition = .used; b.subCondition = .incomplete; b.quantity = 1; b.price = 1234.5; b.status = .extra; b.cost = 0.0005
        var fig1 = BrickLink.Lot(item: fig, color: none)
        fig1.subCondition = .sealed; fig1.quantity = -2; fig1.status = .exclude
        fig1.alternate = true; fig1.alternateID = 2; fig1.counterPart = true; fig1.price = 12.3456789
        var d = BrickLink.Lot(reference: .resolved(brick, .any))
        d.quantity = 4; d.condition = .any; d.have = 1
        var raw = BrickLink.RawReference(itemTypeID: "P", itemID: "99999", colorID: 77)
        raw.itemName = "Mystery"; raw.colorName = "Weird"; raw.categoryID = 9; raw.categoryName = "Cat"; raw.itemTypeName = "Part"
        var e = BrickLink.Lot(reference: .unresolved(raw)); e.quantity = 7; e.price = 0.333333; e.stockroom = .a; e.lotID = 99
        var f = BrickLink.Lot(reference: .unresolved(BrickLink.RawReference(itemTypeID: nil, itemID: "x")))
        f.stockroom = .c; f.comments = "line1\nline2\ttab"
        return [a, b, fig1, d, e, f]
    }

    static func fixture(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "bsx", subdirectory: "Fixtures"))
        return try Data(contentsOf: url)
    }
}

@Suite struct BSXFormatTests {
    typealias Lot = BrickLink.Lot
    let catalog = FormatFixtures.catalog()

    /// Edited, removed and added lots against a difference base, plus GUI state.
    func changedInventory() -> BrickLink.Inventory {
        let c = catalog
        var inv = BrickLink.Inventory(lots: FormatFixtures.lots(c), currencyCode: "EUR")
        inv.lots[0].quantity = 20; inv.lots[0].price = 0.12; inv.lots[0].remarks = "Bin <C>"; inv.lots[0].comments = "new & shiny"
        inv.lots[0].tierPrices[1].price = 0.07; inv.lots[0].retain = false; inv.lots[0].stockroom = .none; inv.lots[0].sale = 0
        inv.lots[4].quantity = 3; inv.lots[4].condition = .used
        inv.lots.remove(at: 1)
        var removed = FormatFixtures.lots(c)[4]
        removed.lotID = 555; removed.reference = .resolved(c.item(typeID: "P", id: "3001")!, .color(c.color(id: 11)!))
        inv.differenceBase[removed.id] = removed
        var added = FormatFixtures.lots(c)[0].duplicated()
        added.quantity = 1
        inv.lots.append(added)
        inv.recordedPurpose = .store
        inv.guiState = [BrickLink.XMLElementNode(name: "GuiState", attributes: [("Application", "BrickStore"), ("Version", "2")],
                                                 children: [.element(.init(name: "ColumnLayout", children: [.text("abc")]))])]
        return inv
    }

    func storeChanges() -> BrickLink.Inventory {
        let brick = catalog.item(typeID: "P", id: "3001")!, red = catalog.color(id: 5)!, black = catalog.color(id: 11)!
        var base = Lot(item: brick, color: red)
        base.lotID = 1; base.quantity = 5; base.price = 1
        var l1 = base
        l1.condition = .used; l1.subCondition = .complete; l1.bulkQuantity = 3; l1.cost = 2; l1.customWeight = 1.5
        l1.reserved = "bob"; l1.retain = true; l1.stockroom = .a; l1.sale = 5; l1.tierPrices[0] = .init(quantity: 2, price: 0.5)
        l1.have = 2; l1.markerText = "m"
        var l2base = base.duplicated(); l2base.lotID = 2
        var l2 = l2base; l2.reference = .resolved(brick, .color(black)); l2.quantity = 0
        var l3base = Lot(reference: .unresolved(.init(itemTypeID: "P", itemID: "zzz", colorID: 3))); l3base.lotID = 3; l3base.quantity = 9
        var l3 = l3base; l3.quantity = 4; l3.price = 2
        var l4base = base.duplicated(); l4base.lotID = 4; l4base.customWeight = 3; l4base.comments = "c"
        var l4 = l4base; l4.customWeight = 0; l4.comments = ""; l4.quantity = 0
        var inv = BrickLink.Inventory(lots: [l1, l2, l3, l4])
        inv.differenceBase = [l1.id: base, l2.id: l2base, l3.id: l3base, l4.id: l4base]
        return inv
    }

    func baseFields() -> BrickLink.Inventory {
        let brick = catalog.item(typeID: "P", id: "3001")!, set = catalog.item(typeID: "S", id: "6020-1")!, red = catalog.color(id: 5)!
        var base = Lot(item: brick, color: red)
        base.quantity = 5; base.lotID = 1; base.price = 1
        let day = Date(timeIntervalSince1970: 1_750_000_000)
        let edits: [(inout Lot) -> Void] = [
            { $0.reference = .resolved(set, .color(self.catalog.color(id: 0)!)) },
            { $0.reference = .resolved(brick, .any) },
            { $0.status = .exclude; $0.markerText = "x"; $0.markerColor = .init(red: 1, green: 2, blue: 3) },
            { $0.lotID = 9; $0.dateAdded = day; $0.dateLastSold = day },
            { $0.reserved = "z" },
            { $0.have = 4 },
            { $0.tierPrices[0].quantity = 3 },
            { $0.customWeight = 2 },
            { $0.quantity = 0; $0.customWeight = 2 },
            { $0.markerColor = .init(red: 1, green: 2, blue: 3, alpha: 128) },
            { $0.reference = .unresolved(.init(itemTypeID: "P", itemID: "nope", colorID: 5)) },
        ]
        var inv = BrickLink.Inventory()
        for edit in edits {
            var lotBase = base.duplicated()
            lotBase.lotID = 1
            var lot = lotBase
            edit(&lot)
            inv.lots.append(lot)
            inv.differenceBase[lot.id] = lotBase
        }
        return inv
    }

    func single() -> BrickLink.Inventory {
        var lot = Lot(item: catalog.item(typeID: "P", id: "3001")!, color: catalog.color(id: 5)!)
        lot.tierPrices[1] = .init(quantity: 5, price: 1); lot.quantity = 1
        lot.dateAdded = Date(timeIntervalSince1970: 0.999); lot.price = 99999999.9995; lot.customWeight = 0.00001
        return BrickLink.Inventory(lots: [lot])
    }

    func legacy() -> BrickLink.Inventory {
        var inv = BrickLink.Inventory(lots: [FormatFixtures.lots(catalog)[1]])
        inv.isLegacyCurrency = true
        return inv
    }

    @Test func writesTheEstablishedFormat() throws {
        #expect(String(decoding: changedInventory().bsxData(changelogID: 77), as: UTF8.self)
            == String(decoding: try FormatFixtures.fixture("changes"), as: UTF8.self))
        #expect(storeChanges().bsxData(changelogID: 0) == (try FormatFixtures.fixture("store-changes")))
        #expect(baseFields().bsxData(changelogID: 0) == (try FormatFixtures.fixture("base-fields")))
        #expect(single().bsxData(changelogID: 0) == (try FormatFixtures.fixture("single")))
        #expect(legacy().bsxData(changelogID: 0) == (try FormatFixtures.fixture("legacy")))
    }

    // "single" and "base-fields" hold weights the format rounds to 0 (a custom weight on 0 items, 0.00001 g).
    @Test(arguments: ["changes", "store-changes", "legacy"])
    func readingAndWritingAgainIsLossless(_ name: String) throws {
        let data = try FormatFixtures.fixture(name)
        let inventory = try BrickLink.Inventory(bsx: data, catalog: catalog)
        let changelogID: UInt32 = name == "changes" ? 77 : 0
        #expect(String(decoding: inventory.bsxData(changelogID: changelogID), as: UTF8.self) == String(decoding: data, as: UTF8.self))
    }

    @Test func readsLotsAndTheirBases() throws {
        var report = BrickLink.ParseReport()
        let inventory = try BrickLink.Inventory(bsx: try FormatFixtures.fixture("changes"), catalog: catalog, report: &report)
        #expect(inventory.currencyCode == "EUR" && !inventory.isLegacyCurrency && inventory.recordedPurpose == .store)
        #expect(report.invalidLotCount == 2) // the unresolved lots stay unresolved
        let original = changedInventory()
        for (read, written) in zip(inventory.lots, original.lots) {
            #expect(read.reference.raw.itemID == written.reference.raw.itemID && read.colorID == written.colorID)
            #expect(read.quantity == written.quantity && read.status == written.status && read.condition == written.condition)
            #expect(read.remarks == written.remarks && read.comments == written.comments && read.stockroom == written.stockroom)
            #expect(read.lotID == written.lotID && read.tierPrices == written.tierPrices && read.have == written.have)
            let base = try #require(inventory.differenceBase[read.id])
            #expect(base.quantity == original.differenceBase(for: written).quantity)
            #expect(abs(base.price - original.differenceBase(for: written).price) < 0.001)
            #expect(base.retain == original.differenceBase(for: written).retain)
        }
        #expect(inventory.lots[2].colorChoice == .any)
        let fields = try BrickLink.Inventory(bsx: try FormatFixtures.fixture("base-fields"), catalog: catalog)
        #expect(fields.lots[1].colorChoice == .any && fields.differenceBase(for: fields.lots[1]).color?.id == 5)
        #expect(fields.differenceBase(for: fields.lots[0]).itemID == "3001" && fields.lots[0].itemID == "6020-1")
        #expect(inventory.guiState.count == 1)

        let store = try BrickLink.Inventory(bsx: try FormatFixtures.fixture("store-changes"), catalog: catalog)
        #expect(store.differenceBase(for: store.lots[1]).colorID == 5) // the base keeps its own color
        #expect(store.differenceBase(for: store.lots[0]).subCondition == .none)
    }

    @Test func readsOlderFiles() throws {
        let xml = """
        <?xml version="1.0"?>
        <BrickStockXML><Inventory><Item><ItemID>3001</ItemID><ItemTypeID>P</ItemTypeID><ColorID>5</ColorID>\
        <Qty>4</Qty><Price>1.5</Price><OrigQty>6</OrigQty><OrigPrice>2</OrigPrice><Retain>Y</Retain>\
        <MarkerColor>#f80</MarkerColor><DateAdded>2024-01-02</DateAdded><Unknown>?</Unknown></Item></Inventory></BrickStockXML>
        """
        let inventory = try BrickLink.Inventory(bsx: Data(xml.utf8), catalog: catalog)
        #expect(inventory.isLegacyCurrency && inventory.currencyCode == "USD" && inventory.recordedPurpose == nil)
        let lot = try #require(inventory.lots.first)
        #expect(lot.color?.id == 5 && lot.quantity == 4 && lot.price == 1.5 && lot.retain)
        #expect(lot.markerColor == BrickLink.RGBA(red: 255, green: 136, blue: 0))
        #expect(lot.dateAdded == Date(timeIntervalSince1970: 1_704_153_600))
        let base = inventory.differenceBase(for: lot)
        #expect(base.quantity == 6 && base.price == 2)
    }

    @Test func rejectsOtherDocuments() {
        #expect(throws: BrickLink.InventoryFormatError.self) { try BrickLink.Inventory(bsx: Data("<INVENTORY/>".utf8), catalog: nil) }
        #expect(throws: BrickLink.InventoryFormatError.self) { try BrickLink.Inventory(bsx: Data("<BrickStoreXML/>".utf8), catalog: nil) }
    }
}
