import Foundation
import Testing
@testable import BrickCore
@testable import BrickInventoryTools

@Suite struct LotReferenceTests {
    /// Part 3001 (red and black known), a colorless set; colors 0, 5 Red, 11 Black.
    static let catalog: BrickLink.Catalog = {
        var w = CatalogWriter(generationDate: Date(timeIntervalSince1970: 1_800_000_000))
        w.colors = [
            BrickLink.Color(id: 0, name: "(Not Applicable)", rgb: nil, type: []),
            BrickLink.Color(id: 5, name: "Red", rgb: nil, type: .solid),
            BrickLink.Color(id: 11, name: "Black", rgb: nil, type: .solid),
        ]
        w.categories = [BrickLink.Category(id: 1, name: "Misc")]
        w.itemTypes = [
            BrickLink.ItemType(code: UInt8(ascii: "P"), name: "Part", hasInventories: false, hasColors: true, hasWeight: true,
                               hasSubConditions: false, categoryIndexes: [0]),
            BrickLink.ItemType(code: UInt8(ascii: "S"), name: "Set", hasInventories: true, hasColors: false, hasWeight: true,
                               hasSubConditions: true, categoryIndexes: [0]),
        ]
        try! w.append(BrickLink.CatalogItem(id: "3001", name: "Brick 2 x 4", itemTypeIndex: 0, categoryIndexes: [0], knownColorIndexes: [1, 2]))
        try! w.append(BrickLink.CatalogItem(id: "6020-1", name: "Magic Shop", itemTypeIndex: 1, categoryIndexes: [0]))
        let url = FileManager.default.temporaryDirectory.appending(path: "LotReferenceTests-\(UUID()).bkct")
        try! w.write(to: url)
        return try! BrickLink.Catalog(contentsOf: url)
    }()

    static let wantedXML = """
    <INVENTORY>
    <ITEM><ITEMTYPE>P</ITEMTYPE><ITEMID>3001</ITEMID><MINQTY>4</MINQTY></ITEM>
    <ITEM><ITEMTYPE>P</ITEMTYPE><ITEMID>3001</ITEMID><COLOR>5</COLOR><MINQTY>2</MINQTY></ITEM>
    <ITEM><ITEMTYPE>S</ITEMTYPE><ITEMID>6020-1</ITEMID><MINQTY>1</MINQTY></ITEM>
    </INVENTORY>
    """

    @Test func wantedItemsWithoutAColorAreAnyColorNotIncomplete() throws {
        let imported = try BrickLink.importXML(Data(Self.wantedXML.utf8), source: .wanted, catalog: Self.catalog)
        let lots = imported.lots
        #expect(lots.map(\.colorChoice) == [.any, .color(Self.catalog.color(id: 5)!), .color(Self.catalog.color(id: 0)!)])
        #expect(lots.allSatisfy { !$0.isIncomplete })
        #expect(!lots[0].errorFields.contains(.color) && !lots[0].errorFields.contains(.itemID))
        #expect(imported.report.invalidLotCount == 0)
    }

    @Test func anyColorSurvivesAWantedListRoundTrip() throws {
        let lots = try BrickLink.importXML(Data(Self.wantedXML.utf8), source: .wanted, catalog: Self.catalog).lots
        let xml = lots.wantedListXML()
        #expect(xml.components(separatedBy: "<COLOR>").count == 2) // only the red one names a color
        let again = try BrickLink.importXML(Data(xml.utf8), source: .wanted, catalog: Self.catalog).lots
        #expect(again.map(\.colorChoice) == lots.map(\.colorChoice))
    }

    @Test func storeExportsSkipAnyColorLots() throws {
        var lots = try BrickLink.importXML(Data(Self.wantedXML.utf8), source: .wanted, catalog: Self.catalog).lots
        for index in lots.indices { lots[index].condition = .new } // wanted lists leave it open; listings can't
        #expect(lots.brickLinkXMLItems(catalog: Self.catalog).count == 2)
    }

    @Test func anyColorLotsOnlyMergeWithEachOther() throws {
        let lots = try BrickLink.importXML(Data(Self.wantedXML.utf8), source: .wanted, catalog: Self.catalog).lots
        var any2 = lots[0]
        any2.duplicatedIdentity()
        #expect(lots[0].isSameStock(as: any2))
        #expect(!lots[0].isSameStock(as: lots[1]))
    }

    @Test func settingTheColorAndItem() throws {
        let item = try #require(Self.catalog.item(typeID: "P", id: "3001"))
        let set = try #require(Self.catalog.item(typeID: "S", id: "6020-1"))
        var lot = BrickLink.Lot(item: item, color: Self.catalog.color(id: 5))
        lot.setColor(.any)
        #expect(lot.colorChoice == .any)
        lot.change(to: item)
        #expect(lot.colorChoice == .any) // any stays any for colored items
        lot.change(to: set)
        #expect(lot.color?.id == 0)
        lot.setColor(.any) // colorless items can't be any color
        #expect(lot.color?.id == 0)
        lot.change(to: item)
        #expect(lot.color?.id == 11 || lot.color?.id == 5) // falls back to a real color

        var raw = BrickLink.Lot()
        raw.setColor(.color(Self.catalog.color(id: 5)!))
        #expect(raw.isIncomplete && raw.colorID == 5)
    }

    @Test func valuesStayInRange() {
        var lot = BrickLink.Lot()
        lot.sale = 150; #expect(lot.sale == 99)
        lot.sale = -5; #expect(lot.sale == 0)
        lot.bulkQuantity = 0; #expect(lot.bulkQuantity == 1)
        lot.price = -1; #expect(lot.price == 0)
        lot.price = .nan; #expect(lot.price == 0)
        lot.cost = .infinity; #expect(lot.cost == 0)
        lot.have = -2; #expect(lot.have == 0)
        lot.customWeight = -1; #expect(!lot.hasCustomWeight)
        lot.quantity = -3; #expect(lot.quantity == -3)
        lot.tierPrices[1].quantity = -4; lot.tierPrices[1].price = -1
        #expect(lot.tierPrices[1] == .init())
        #expect(lot.tierPrices.count == 3 && !lot.tierPrices.isUsed)
        lot.tierPrices[2] = .init(quantity: 10, price: 0.5)
        #expect(lot.tierPrices.isUsed && lot.tierPrices.last?.quantity == 10)
    }

    @Test func lotsDeriveTheirIdentifiers() throws {
        let item = try #require(Self.catalog.item(typeID: "P", id: "3001"))
        let any = BrickLink.Lot(reference: .resolved(item, .any))
        #expect(any.itemID == "3001" && any.itemTypeID == "P" && any.itemTypeName == "Part" && any.categoryName == "Misc")
        #expect(any.colorID == 0 && any.colorName.isEmpty)
        let red = BrickLink.Lot(item: item, color: Self.catalog.color(id: 5))
        #expect(red.colorID == 5 && red.colorName == "Red" && red.itemName == "Brick 2 x 4")
        var raw = BrickLink.RawReference(itemTypeID: "P", itemID: "nope")
        raw.categoryID = 7
        let unresolved = BrickLink.Lot(reference: .unresolved(raw))
        #expect(unresolved.itemID == "nope" && unresolved.colorID == BrickLink.Color.invalidID && unresolved.categoryID == 7)
    }
}

private extension BrickLink.Lot {
    mutating func duplicatedIdentity() { self = duplicated() }
}
