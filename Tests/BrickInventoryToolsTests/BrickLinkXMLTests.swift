import Foundation
import Testing
@testable import BrickCore
@testable import BrickInventoryTools

@Suite struct BrickLinkXMLTests {
    let catalog = FormatFixtures.catalog()

    @Test func uploadListsWhatCanBeListed() {
        let items = FormatFixtures.lots(catalog).brickLinkXMLItems(catalog: catalog)
        // Excluded, any-color and unresolved lots stay out.
        #expect(items.count == 2)
        #expect(items[0] == "<ITEM><ITEMTYPE>P</ITEMTYPE><ITEMID>3001</ITEMID><COLOR>5</COLOR><CATEGORY>1</CATEGORY><CONDITION>N</CONDITION>"
            + "<QTY>12</QTY><BULK>5</BULK><PRICE>0.100</PRICE><MYCOST>0.052</MYCOST><SALE>15</SALE><TQ1>10</TQ1><TP1>0.090</TP1>"
            + "<TQ2>50</TQ2><TP2>0.085</TP2><TQ3>100</TQ3><TP3>0.080</TP3><RETAIN>Y</RETAIN><STOCKROOM>Y</STOCKROOM>"
            + "<STOCKROOMID>B</STOCKROOMID><BUYERUSERNAME>buyer1</BUYERUSERNAME><REMARKS>Bin A&amp;amp;B &amp;lt;1&amp;gt;</REMARKS>"
            + "<DESCRIPTION>Nice &amp;amp; &amp;lt;clean&amp;gt; &quot;bricks&quot;</DESCRIPTION><MYWEIGHT>2.5000</MYWEIGHT></ITEM>")
        #expect(items[1] == "<ITEM><ITEMTYPE>S</ITEMTYPE><ITEMID>6020-1</ITEMID><COLOR>0</COLOR><CATEGORY>1</CATEGORY><CONDITION>U</CONDITION>"
            + "<SUBCONDITION>I</SUBCONDITION><QTY>1</QTY><PRICE>1234.500</PRICE><MYCOST>0.001</MYCOST></ITEM>")
        #expect(FormatFixtures.lots(catalog).brickLinkXML(catalog: catalog) == "<INVENTORY>" + items.joined() + "</INVENTORY>")
    }

    @Test func textsAreEscapedOnceWithoutTheWorkarounds() {
        let plain = FormatFixtures.catalog([])
        let item = FormatFixtures.lots(plain).brickLinkXMLItems(catalog: plain)[0]
        #expect(item.contains("<REMARKS>Bin A&amp;B &lt;1&gt;</REMARKS>"))
        #expect(item.contains("<DESCRIPTION>Nice &amp; &lt;clean&gt; &quot;bricks&quot;</DESCRIPTION>"))
    }

    @Test func wantedListsAndInventoryRequests() {
        let lots = FormatFixtures.lots(catalog)
        #expect(lots.wantedListXML(wantedListID: "42") == "<INVENTORY>"
            + "<ITEM><ITEMTYPE>P</ITEMTYPE><ITEMID>3001</ITEMID><COLOR>5</COLOR><CONDITION>N</CONDITION><MINQTY>12</MINQTY>"
            + "<QTYFILLED>3</QTYFILLED><MAXPRICE>0.100</MAXPRICE><REMARKS>Bin A&amp;amp;B &amp;lt;1&amp;gt;</REMARKS><WANTEDLISTID>42</WANTEDLISTID></ITEM>"
            + "<ITEM><ITEMTYPE>S</ITEMTYPE><ITEMID>6020-1</ITEMID><CONDITION>U</CONDITION><MINQTY>1</MINQTY><MAXPRICE>1234.500</MAXPRICE>"
            + "<WANTEDLISTID>42</WANTEDLISTID></ITEM>"
            + "<ITEM><ITEMTYPE>P</ITEMTYPE><ITEMID>3001</ITEMID><MINQTY>4</MINQTY><QTYFILLED>1</QTYFILLED><WANTEDLISTID>42</WANTEDLISTID></ITEM>"
            + "</INVENTORY>")
        #expect(lots.inventoryRequestXML() == "<INVENTORY>"
            + "<ITEM><ITEMTYPE>P</ITEMTYPE><ITEMID>3001</ITEMID><COLOR>5</COLOR><QTY>12</QTY></ITEM>"
            + "<ITEM><ITEMTYPE>S</ITEMTYPE><ITEMID>6020-1</ITEMID><COLOR>0</COLOR><QTY>1</QTY><EXTRA>Y</EXTRA></ITEM></INVENTORY>")
    }

    @Test func massUpdateSendsChangedColumns() throws {
        let brick = try #require(catalog.item(typeID: "P", id: "3001")), red = try #require(catalog.color(id: 5))
        var base = BrickLink.Lot(item: brick, color: red)
        base.lotID = 1; base.quantity = 5; base.price = 1; base.retain = true; base.sale = 10; base.stockroom = .b
        var inventory = BrickLink.Inventory(lots: [base, base.duplicated(), base.duplicated(), base.duplicated()])
        for index in 1 ..< 4 { inventory.lots[index].lotID = UInt32(index + 1) }
        inventory.resetDifferenceBase()
        var gone = base.duplicated(); gone.lotID = 9
        inventory.differenceBase[gone.id] = gone

        inventory.lots[0].quantity = 2; inventory.lots[0].retain = false; inventory.lots[0].sale = 0; inventory.lots[0].stockroom = .none
        inventory.lots[0].tierPrices[2] = .init(quantity: 20, price: 0.5); inventory.lots[0].remarks = "a & b"
        inventory.lots[1].quantity = 0; inventory.lots[1].retain = false // sold out: deleted
        inventory.lots[2].condition = .used; inventory.lots[2].markerText = "local only"
        inventory.lots[3].markerText = "local only"
        inventory.lots.append(BrickLink.Lot(item: brick, color: red)) // added: needs an upload

        #expect(inventory.brickLinkUpdateXMLItems(catalog: catalog) == [
            "<ITEM><LOTID>1</LOTID><QTY>-3</QTY><SALE>0</SALE><TQ1>0</TQ1><TP1>0.000</TP1><TQ2>0</TQ2><TP2>0.000</TP2><TQ3>20</TQ3>"
                + "<TP3>0.500</TP3><RETAIN>N</RETAIN><STOCKROOM>N</STOCKROOM><REMARKS>a &amp;amp; b</REMARKS></ITEM>",
            "<ITEM><LOTID>2</LOTID><DELETE>Y</DELETE></ITEM>",
            "<ITEM><LOTID>3</LOTID><CONDITION>U</CONDITION></ITEM>",
            "<ITEM><LOTID>9</LOTID><DELETE>Y</DELETE></ITEM>",
        ])
        #expect(inventory.removedStoreLots.map(\.lotID) == [9])

        inventory.lots[0].quantity = 9
        #expect(inventory.brickLinkUpdateXMLItems(catalog: catalog)[0].contains("<QTY>+4</QTY>"))
    }

    @Test func readsStoreDownloads() throws {
        let xml = """
        <INVENTORY><ITEM><ITEMTYPE>P</ITEMTYPE><ITEMID>3001</ITEMID><COLOR>5</COLOR><CATEGORY>1</CATEGORY><QTY>12</QTY>\
        <PRICE>0.1</PRICE><CONDITION>U</CONDITION><SUBCONDITION>S</SUBCONDITION><BULK>3</BULK><SALE>10</SALE>\
        <DESCRIPTION>a &amp;amp; b &amp;lt;i&amp;gt;</DESCRIPTION><REMARKS>r &amp;lt;x&amp;gt;</REMARKS><STOCKROOM>Y</STOCKROOM>\
        <RETAIN>Y</RETAIN><BUYERUSERNAME>bob</BUYERUSERNAME><MYCOST>0.5</MYCOST><MYWEIGHT>1.25</MYWEIGHT><TQ1>5</TQ1><TP1>0.09</TP1>\
        <LOTID>77</LOTID></ITEM>\
        <ITEM><ITEMTYPE>P</ITEMTYPE><ITEMID>3001</ITEMID><COLOR>11</COLOR><STOCKROOM>N</STOCKROOM><STOCKROOMID>C</STOCKROOMID></ITEM>\
        <ITEM><ITEMTYPE>P</ITEMTYPE><ITEMID>3001</ITEMID><COLOR>11</COLOR><STOCKROOMID>C</STOCKROOMID></ITEM></INVENTORY>
        """
        let imported = try BrickLink.importXML(Data(xml.utf8), source: .store, catalog: catalog)
        #expect(imported.purpose == .store && imported.inventory.recordedPurpose == .store && imported.report.invalidLotCount == 0)
        let lot = imported.lots[0]
        #expect(lot.color?.id == 5 && lot.quantity == 12 && lot.price == 0.1 && lot.condition == .used && lot.subCondition == .sealed)
        #expect(lot.comments == "a & b <i>" && lot.remarks == "r <x>" && lot.stockroom == .a && lot.retain && lot.reserved == "bob")
        #expect(lot.cost == 0.5 && lot.customWeight == 1.25 && lot.tierPrices[0] == .init(quantity: 5, price: 0.09) && lot.lotID == 77)
        #expect(imported.lots[1].stockroom == .none && imported.lots[2].stockroom == .c)

        let plain = try BrickLink.importXML(Data(xml.utf8), source: .plainOrWanted, catalog: FormatFixtures.catalog([]))
        #expect(plain.purpose == .store && plain.lots[0].comments == "a &amp; b &lt;i&gt;")
    }

    @Test func readsWantedLists() throws {
        let xml = "<INVENTORY><ITEM><ITEMTYPE>P</ITEMTYPE><ITEMID>3001</ITEMID><MINQTY>1,000</MINQTY><QTYFILLED>4</QTYFILLED>"
            + "<MAXPRICE>0.25</MAXPRICE><QTY>3</QTY></ITEM><ITEM><ITEMTYPE>S</ITEMTYPE><ITEMID>6020-1</ITEMID><CONDITION>N</CONDITION></ITEM></INVENTORY>"
        let imported = try BrickLink.importXML(Data(xml.utf8), catalog: catalog)
        #expect(imported.purpose == .build)
        #expect(imported.lots[0].quantity == 1000 && imported.lots[0].have == 4 && imported.lots[0].price == 0.25)
        #expect(imported.lots[0].colorChoice == .any && imported.lots[0].condition == .any)
        #expect(imported.lots[1].condition == .new && imported.lots[1].color?.id == 0)
    }

    @Test func readsOrdersWithTheirQuirks() throws {
        let xml = "<ORDERS><ORDER><ORDERID>1</ORDERID><ITEM><ITEMTYPE>P</ITEMTYPE><ITEMID>3001</ITEMID><COLOR>11</COLOR>"
            + "<QTY>1,500</QTY><PRICE>0.5</PRICE><CONDITION>N</CONDITION><ORDERBATCH>b2</ORDERBATCH><REMARKS>Tom & Jerry &amp; co</REMARKS>"
            + "</ITEM></ORDER></ORDERS>"
        let imported = try BrickLink.importXML(Data(xml.utf8), source: .order, catalog: catalog)
        #expect(imported.purpose == .purchase)
        let lot = try #require(imported.lots.first)
        #expect(lot.quantity == 1500 && lot.markerText == "b2" && lot.remarks == "Tom & Jerry & co" && lot.color?.id == 11)
        #expect(throws: BrickLink.InventoryFormatError.self) { try BrickLink.importXML(Data("<ORDER/>".utf8), source: .plain, catalog: nil) }
        #expect(throws: BrickLink.InventoryFormatError.self) {
            try BrickLink.importXML(Data("<INVENTORY/>".utf8), source: .order, catalog: nil)
        }
    }

    @Test func readsTheDocumentCurrency() throws {
        let cad = Data("<INVENTORY><ITEM><BASECURRENCYCODE>CAD</BASECURRENCYCODE></ITEM><ITEM><BASECURRENCYCODE>CAD</BASECURRENCYCODE></ITEM></INVENTORY>".utf8)
        #expect(try BrickLink.importXML(cad, catalog: nil).currencyCode == "CAD")
        #expect(try BrickLink.importXML(Data("<INVENTORY><ITEM/></INVENTORY>".utf8), catalog: nil).currencyCode == "USD")
        let mixed = Data("<INVENTORY><ITEM><BASECURRENCYCODE>CAD</BASECURRENCYCODE></ITEM><ITEM><BASECURRENCYCODE>EUR</BASECURRENCYCODE></ITEM></INVENTORY>".utf8)
        #expect(throws: BrickLink.InventoryFormatError.self) { try BrickLink.importXML(mixed, catalog: nil) }
    }
}
