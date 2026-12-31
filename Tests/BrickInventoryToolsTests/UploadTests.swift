import Foundation
import Testing
@testable import BrickCore
@testable import BrickInventoryTools

@Suite struct UploadTests {
    let catalog = FormatFixtures.catalog()

    @Test func batchesSplitItems() {
        let upload = BrickLink.Upload(items: (0 ..< 5).map { "<ITEM>\($0)</ITEM>" }, page: BrickLink.WebPage.inventoryUpload)
        let batches = upload.batches(of: 2)
        #expect(batches.map(\.lots) == [0 ..< 2, 2 ..< 4, 4 ..< 5])
        #expect(batches[2].xml == "<INVENTORY><ITEM>4</ITEM></INVENTORY>")
        #expect(upload.batches().count == 1 && upload.batches(of: 0).first?.xml == upload.xml)
        #expect(BrickLink.Upload(items: [], page: BrickLink.WebPage.inventoryUpload).batches().isEmpty)
    }

    @Test func pages() {
        #expect(BrickLink.WebPage.inventoryUpdate.absoluteString == "https://www.bricklink.com/invXML.asp#update")
        #expect(BrickLink.WebPage.orderList(received: false).absoluteString == "https://www.bricklink.com/orders.asp?viewType=O")
        #expect(BrickLink.WebPage.storeLot(77).absoluteString == "https://www.bricklink.com/inventory_detail.asp?invID=77")
        #expect(BrickLink.WebPage.order("123").absoluteString == "https://www.bricklink.com/orderDetail.asp?ID=123")
    }

    /// Four store lots, a removed store lot, then: a quantity + price change, a sold-out lot, a remarks change,
    /// a local-only change, an added lot and an excluded changed lot.
    func storeInventory() throws -> BrickLink.Inventory {
        let brick = try #require(catalog.item(typeID: "P", id: "3001")), red = try #require(catalog.color(id: 5))
        var base = BrickLink.Lot(item: brick, color: red)
        base.quantity = 5; base.price = 1
        var inventory = BrickLink.Inventory(lots: (1 ... 5).map { _ in base.duplicated() })
        for index in inventory.lots.indices { inventory.lots[index].lotID = UInt32(index + 1) }
        inventory.resetDifferenceBase()
        var gone = base.duplicated(); gone.lotID = 9
        inventory.differenceBase[gone.id] = gone

        inventory.lots[0].quantity = 7; inventory.lots[0].price = 2
        inventory.lots[1].quantity = 0
        inventory.lots[2].remarks = "A1"
        inventory.lots[3].markerText = "local only"
        inventory.lots[4].status = .exclude; inventory.lots[4].price = 3
        inventory.lots.append(BrickLink.Lot(item: brick, color: red))
        return inventory
    }

    @Test func massUpdateCountsChanges() throws {
        let upload = try storeInventory().massUpdate(catalog: catalog)
        #expect(upload.page == BrickLink.WebPage.inventoryUpdate)
        #expect(upload.warnings == [.lotsWithoutLotID])
        #expect(upload.changes.lots == 4 && upload.changes.quantity == 1 && upload.changes.price == 1)
        #expect(upload.changes.removals == 2 && upload.changes.otherFields == 1)
        #expect(upload.xml.contains("<LOTID>9</LOTID><DELETE>Y</DELETE>"))
    }

    @Test func massUpdateWarnings() throws {
        var inventory = try storeInventory()
        inventory.lots.removeLast()
        inventory.resetDifferenceBase()
        let unchanged = inventory.massUpdate(catalog: catalog)
        #expect(unchanged.items.isEmpty && unchanged.warnings == [.noDifferences] && unchanged.changes == .init())

        inventory.lots[1].lotID = 1
        #expect(inventory.massUpdate(catalog: catalog).warnings.contains(.duplicateLotIDs))
    }

    @Test func uploads() throws {
        let inventory = try storeInventory()
        #expect(inventory.massUpload(catalog: catalog).changes.lots == 5) // the excluded lot stays out
        let added = inventory.addedLotsUpload(catalog: catalog)
        #expect(added.items.count == 1 && added.page == BrickLink.WebPage.inventoryUpload && added.warnings.isEmpty)
        let wanted = inventory.wantedListUpload(wantedListID: 42)
        #expect(wanted.page == BrickLink.WebPage.wantedListUpload && wanted.xml.contains("<WANTEDLISTID>42</WANTEDLISTID>"))
        #expect(BrickLink.Inventory().massUpload(catalog: catalog).warnings == [.noDifferences])
    }
}
