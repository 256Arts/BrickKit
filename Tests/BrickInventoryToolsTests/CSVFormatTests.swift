import Foundation
import Testing
@testable import BrickCore
@testable import BrickInventoryTools

@Suite struct CSVFormatTests {
    typealias CSV = BrickLink.CSV

    @Test func splitsRecords() {
        let table = CSV.records(in: "\u{FEFF}id,note\r\n\n3001,\"2x4, \"\"red\"\"\r\nbin\"\r4,x\"y\n")
        #expect(table.rows == [["id", "note"], ["3001", "2x4, \"red\"\nbin"], ["4", "x\"y"]])
        #expect(!table.isTruncated && !table.hasUnterminatedQuote)
        #expect(CSV.records(in: "a,,\"\"\nb").rows == [["a", "", ""], ["b"]])
    }

    @Test func limitsAndUnterminatedQuotes() {
        let tabs = CSV.records(in: "a\tb\n\n\nc\td\n", delimiter: "\t", limit: 1)
        #expect(tabs.rows == [["a", "b"]] && tabs.isTruncated)
        #expect(!CSV.records(in: "a\n\n", limit: 1).isTruncated) // only blank lines left
        let open = CSV.records(in: "x,\"never closed\nstill")
        #expect(open.rows == [["x", "never closed\nstill"]] && open.hasUnterminatedQuote)
        #expect(CSV.records(in: "a¦b", delimiter: "¦").rows == [["a", "b"]])
    }

    @Test func guessesTheDelimiter() {
        #expect(CSV.delimiter(guessingFrom: "a\tb,c\n") == "\t")
        #expect(CSV.delimiter(guessingFrom: "a;b\n1,5;2") == ";")
        #expect(CSV.delimiter(guessingFrom: "a;b,c") == ",")
    }

    @Test func mapsHeadersToLotColumns() {
        #expect(CSV.columns(forHeader: ["ColorID", "item_no", "Purchase Price", "Price", "Bulk Qty", "Public Notes", "Notes", "Element"])
            == [.colorID, .field(.itemID), .field(.cost), .field(.price), .field(.bulk), .field(.comments), .field(.remarks), .elementID])
        #expect(CSV.columns(forHeader: ["Colour", "Colour", "Désignation", "Name"]) == [.field(.color), .ignore, .ignore, .field(.description)])
    }

    @Test func exportOpensWithTheSameColumns() throws {
        let header = try #require(CSV.records(in: BrickLink.Inventory().csv()).rows.first)
        #expect(CSV.columns(forHeader: header) == CSV.exportColumns.map(\.column))
    }

    @Test func exportRoundTrips() throws {
        let catalog = FormatFixtures.catalog()
        let lots = Array(FormatFixtures.lots(catalog).prefix(2))
        let (inventory, report) = CSV.inventory(from: Data(BrickLink.Inventory(lots: lots).csv().utf8), catalog: catalog)
        #expect(report.invalidLotCount == 0)
        #expect(inventory.lots.map(\.item) == lots.map(\.item) && inventory.lots.map(\.color) == lots.map(\.color))
        #expect(inventory.lots.map(\.comments) == lots.map(\.comments) && inventory.lots.map(\.quantity) == lots.map(\.quantity))
        #expect(inventory.lots[0].sale == 15 && inventory.lots[0].bulkQuantity == 5 && inventory.lots[1].condition == .used)
    }

    @Test func readsRowsWithoutCatalog() {
        let rows = [["Type", "Item No", "Color", "Cond", "Qty", "Price", "Sale"],
                    ["Minifigure", "sw0001", "", "Gebraucht", "", "€ 1.234,50", "10 %"],
                    ["", "3001", "Bogus", "n", "2", "0.5", ""],
                    ["", "3001", "11", "", "3", "", ""],
                    [" ", "", "", "", "", "", ""]]
        let options = CSV.Options(locale: Locale(identifier: "de_DE"))
        let (lots, report) = CSV.lots(from: rows.dropFirst(), columns: CSV.columns(forHeader: rows[0]), options: options, catalog: nil)
        #expect(lots.count == 3 && report.invalidLotCount == 0)
        #expect(lots[0].itemTypeID == "M" && lots[0].colorID == BrickLink.Color.invalidID && lots[0].condition == .used)
        #expect(lots[0].quantity == 1 && lots[0].price == 1234.5 && lots[0].sale == 10)
        #expect(lots[1].itemTypeID == "P" && lots[1].colorName == "Bogus" && lots[1].condition == .new)
        #expect(lots[1].price == 0.5) // plain notation when the locale's separator isn't there
        #expect(lots[2].colorID == 11)
    }

    @Test func elementIDsNameItemAndColor() {
        let catalog = FormatFixtures.catalog()
        let (lots, report) = CSV.lots(from: [["300121", "6"], ["999", "1"]], columns: [.elementID, .field(.quantity)], catalog: catalog)
        #expect(lots.count == 1 && report.invalidLotCount == 0)
        #expect(lots[0].itemID == "3001" && lots[0].color?.id == 5 && lots[0].quantity == 6)
    }
}
