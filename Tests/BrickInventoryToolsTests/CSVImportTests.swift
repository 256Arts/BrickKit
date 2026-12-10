import Foundation
import Testing
@testable import BrickCore
@testable import BrickInventoryTools

@Suite struct CSVImportTests {
    typealias CSV = BrickLink.CSVImport

    @Test func splitsRecords() {
        let table = CSV.tokenize("\u{FEFF}id,note\r\n\n3001,\"2x4, \"\"red\"\"\r\nbin\"\r4,x\"y\n")
        #expect(table.rows == [["id", "note"], ["3001", "2x4, \"red\"\nbin"], ["4", "x\"y"]])
        #expect(!table.isTruncated && !table.hasUnterminatedQuote)
    }

    @Test func capsAndUnterminatedQuotes() {
        let tabs = CSV.tokenize("a\tb\n\n\nc\td\n", delimiter: "\t", maxRecords: 1)
        #expect(tabs.rows == [["a", "b"]] && tabs.isTruncated)
        #expect(!CSV.tokenize("a\n\n", maxRecords: 1).isTruncated) // only blank lines left
        let open = CSV.tokenize("x,\"never closed\nstill")
        #expect(open.rows == [["x", "never closed\nstill"]] && open.hasUnterminatedQuote)
        #expect(CSV.tokenize("a¦b", delimiter: "¦").rows == [["a", "b"]])
    }

    @Test func guessesFields() {
        #expect(CSV.guessMapping(header: ["ColorID", "item_no", "Purchase Price", "Price", "Bulk Qty", "Public Notes", "Notes"])
            == [.colorID, .itemID, .cost, .price, .bulk, .comments, .remarks])
        #expect(CSV.guessMapping(header: ["Colour", "Colour", "Désignation"]) == [.colorName, .ignore, .ignore])
    }

    @Test func exportHeadersRoundTrip() throws {
        let header = try #require(CSV.tokenize(BrickLink.Inventory().csv()).rows.first)
        #expect(CSV.guessMapping(header: header) == [.itemType, .itemID, .ignore, .colorID, .colorName, .condition,
                                                     .quantity, .price, .cost, .bulk, .sale, .comments, .remarks])
    }

    @Test func readsRowsWithoutCatalog() {
        let rows = [["Type", "Item No", "Color", "Cond", "Qty", "Price", "Sale"],
                    ["Minifigure", "sw0001", "", "Gebraucht", "", "€ 1.234,50", "10 %"],
                    ["", "3001", "Bogus", "n", "2", "0.5", ""],
                    [" ", "", "", "", "", "", ""]]
        let options = CSV.Options(locale: Locale(identifier: "de_DE"))
        let (lots, report) = CSV.lots(from: rows, mapping: CSV.guessMapping(header: rows[0]), options: options, catalog: nil)
        #expect(lots.count == 2 && report.invalidLotCount == 0)
        #expect(lots[0].itemTypeID == "M" && lots[0].colorID == 0 && lots[0].condition == .used)
        #expect(lots[0].quantity == 1 && lots[0].price == 1234.5 && lots[0].sale == 10)
        #expect(lots[1].itemTypeID == "P" && lots[1].colorName == "Bogus" && lots[1].condition == .new)
        #expect(lots[1].price == 0.5) // POSIX fallback
    }
}
