import Foundation
import Testing
@testable import BrickCore
@testable import BrickInventoryTools

private func lot(_ id: String, name: String, color: String = "Blue", quantity: Int = 1, price: Double = 0,
                 condition: BrickLink.Condition = .new, status: BrickLink.Status = .include) -> BrickLink.Lot {
    var lot = BrickLink.Lot()
    var incomplete = BrickLink.RawReference()
    incomplete.itemID = id
    incomplete.itemName = name
    incomplete.colorName = color
    lot.reference = .unresolved(incomplete)
    lot.quantity = quantity
    lot.price = price
    lot.condition = condition
    lot.status = status
    return lot
}

private let inventory = BrickLink.Inventory(lots: [
    lot("3001", name: "Brick 2 x 4", color: "Blue", quantity: 10, price: 0.25),
    lot("3003", name: "Brick 2 x 2", color: "Red", quantity: 4, price: 0.1, condition: .used),
    lot("3023", name: "Plate 1 x 2", color: "Light Bluish Gray", quantity: 0, price: 1.5, status: .extra),
    lot("973pb001", name: "Torso", color: "White", quantity: 1, price: 2, status: .exclude),
])

private func ids(_ query: String) -> [String] {
    inventory.rows(matching: BrickLink.Filter.parse(query)).map(\.lot.itemID)
}

@Suite struct WordPrefixTests {
    @Test func matchesFromTheStartOfWords() {
        #expect("Glow In Dark White".containsWordPrefix("whi"))
        #expect("Glow In Dark White".containsWordPrefix("dark wh"))
        #expect(!"White".containsWordPrefix("te"))
        #expect(!"Item".containsWordPrefix("te"))
        #expect(!"11.1".containsWordPrefix("1.1"))
        #expect("Shelf 1.1".containsWordPrefix("1.1"))
        #expect("B-11.1".containsWordPrefix("11"))
        #expect("3001pb01".containsWordPrefix("pb01"))
        #expect("Crème".containsWordPrefix("creme"))
        #expect("a(b)".containsWordPrefix("(b"))
    }

    @Test func catalogBytesUseTheSameRule() {
        func contains(_ text: String, _ term: String) -> Bool {
            let text = Array(text.utf8), term = Array(term.utf8)
            return text.withUnsafeBufferPointer { t in
                term.withUnsafeBytes { WordSearch.contains(t.baseAddress!, length: t.count, term: $0) }
            }
        }
        #expect(contains("glow in dark white", "whi"))
        #expect(!contains("white item", "te"))
        #expect(!contains("11.1", "1.1"))
        #expect(contains("x 11.1 1.1", "1.1"))
        #expect(contains("3001pb01", "pb01"))
    }

    @Test func filterUsesWordPrefixes() {
        #expect(ids("whi") == ["973pb001"])
        #expect(ids("te").isEmpty)
        #expect(ids("late").isEmpty)
        #expect(ids("pla") == ["3023"])
    }
}

@Suite struct FilterParserTests {
    typealias Filter = BrickLink.Filter

    @Test func plainWordsAllHaveToMatch() {
        #expect(Filter.parse("brick") == [Filter(value: "brick")])
        #expect(Filter.parse("brick blue") == [Filter(value: "brick"), Filter(value: "blue")])
        #expect(Filter.parse(#""2 x  4" -red"#) == [Filter(value: "2 x 4"), Filter(value: "red", isExcluded: true)])
        #expect(ids("brick") == ["3001", "3003"])
        #expect(ids("brick blue") == ["3001"])
        #expect(ids(#""brick 2 x 2""#) == ["3003"])
        #expect(ids("brick -red") == ["3001"])
    }

    @Test func fieldsAndRelations() {
        #expect(Filter.parse("color:blue") == [Filter(field: .color, value: "blue")])
        #expect(Filter.parse("color: blue") == [Filter(field: .color, value: "blue")])
        #expect(Filter.parse(#"Color="Light Gray""#) == [Filter(field: .color, relation: .equals, value: "Light Gray")])
        #expect(Filter.parse("qty>=5 price<1") == [
            Filter(field: .quantity, relation: .greaterOrEqual, value: "5"),
            Filter(field: .price, relation: .less, value: "1"),
        ])
        #expect(Filter.parse("tier1price≤2 itemid:30") == [
            Filter(field: .tierP1, relation: .lessOrEqual, value: "2"), Filter(field: .itemID, value: "30"),
        ])
        #expect(Filter.parse("-status:exclude") == [Filter(field: .status, value: "exclude", isExcluded: true)])
    }

    @Test func unknownFieldsAndUnfinishedTermsStayText() {
        #expect(Filter.parse("box:3 10:30") == [Filter(value: "box:3"), Filter(value: "10:30")])
        #expect(Filter.parse("").isEmpty)
        #expect(Filter.parse("color") == [Filter(value: "color")])
        #expect(Filter.parse("color:").isEmpty)
        #expect(Filter.parse("color: ").isEmpty)
        #expect(Filter.parse(#"remarks:"""#) == [Filter(field: .remarks, value: "")])
        #expect(Filter.parse(#"- -- """#) == [Filter(value: "-"), Filter(value: "--")])
    }

    @Test func labelsAndQueryText() {
        #expect(Filter(field: .color, relation: .equals, value: "Light Gray").label == "Color is Light Gray")
        #expect(Filter(field: .quantity, relation: .greaterOrEqual, value: "5").label == "Quantity ≥ 5")
        #expect(Filter(field: .color, value: "red", isExcluded: true).label == "Not Color: red")
        #expect(Filter(value: "brick").label == "brick")
        let filters = [Filter(field: .color, relation: .equals, value: "Light Gray"), Filter(value: "2 x 4", isExcluded: true),
                       Filter(field: .remarks, value: ""), Filter(field: .tierP2, relation: .greater, value: "0.5")]
        #expect(Filter.parse(filters.map(\.queryText).joined(separator: " ")) == filters)
    }

    @Test func fieldSuggestions() {
        #expect(Filter.fieldSuggestions(for: "co") == [.color, .condition, .cost, .comments])
        #expect(Filter.fieldSuggestions(for: "tier").count == 6)
        #expect(Filter.fieldSuggestions(for: "tier 1") == [.tierQ1, .tierP1])
        #expect(Filter.fieldSuggestions(for: "").isEmpty)
        let name = Filter.shorthandName(.itemID)
        #expect(Filter.fieldSuggestions(for: name).first { Filter.shorthandName($0) == name } == .itemID)
    }
}

@Suite struct FilterMatchingTests {
    @Test func numbers() {
        #expect(ids("quantity>3") == ["3001", "3003"])
        #expect(ids("qty=0") == ["3023"])
        #expect(ids("qty:0") == ["3023"])
        #expect(ids("price<=0.25") == ["3001", "3003"])
        #expect(ids("quantity<2.5") == ["3023", "973pb001"])
        #expect(ids("-qty<2") == ["3001", "3003"])
        #expect(ids("qty>many").isEmpty)
    }

    @Test func choicesMatchByName() {
        #expect(ids("condition:used") == ["3003"])
        #expect(ids("status=extra") == ["3023"])
        #expect(ids("status:ex") == ["3023", "973pb001"])
        #expect(ids("-status:include") == ["3023", "973pb001"])
        #expect(ids("status=ex").isEmpty)
    }

    @Test func text() {
        #expect(ids("color:light") == ["3023"])
        #expect(ids("color:gray") == ["3023"])
        #expect(ids("-color:blu") == ["3003", "973pb001"])
        #expect(ids("color=red") == ["3003"])
        #expect(ids("color=re").isEmpty)
        #expect(ids("id:973") == ["973pb001"])
        #expect(ids("id=3003") == ["3003"])
        #expect(ids(#"remarks="""#).count == 4)
        #expect(ids("name:plate") == ["3023"])
    }

    @Test func plainTextSearchesNameIDColorAndNotes() {
        #expect(ids("3003") == ["3003"])
        #expect(ids("gray") == ["3023"])
        // Quantities, prices and statuses only match with a field.
        #expect(ids("10").isEmpty)
        #expect(ids("exclude").isEmpty)
    }

    @Test func dates() throws {
        var dated = inventory
        let calendar = Calendar.current
        dated.lots[0].dateAdded = calendar.date(from: DateComponents(year: 2025, month: 6, day: 15, hour: 12))
        dated.lots[1].dateAdded = calendar.date(from: DateComponents(year: 2026, month: 12, day: 1, hour: 9))
        func ids(_ query: String) -> [String] { dated.rows(matching: BrickLink.Filter.parse(query)).map(\.lot.itemID) }
        #expect(ids("added:2026") == ["3003"])
        #expect(ids("added:2025-06-15") == ["3001"])
        #expect(ids("added<2026-12") == ["3001"])
        #expect(ids("added<=2026-12") == ["3001", "3003"])
        #expect(ids("added>2025") == ["3003"])
        #expect(ids("added>=2025-06") == ["3001", "3003"])
        #expect(ids("added:soon").isEmpty)
    }
}

@Suite struct InventoryRowTests {
    @Test func sortingByField() {
        let rows = inventory.rows()
        #expect(rows.sorted(using: BrickLink.LotComparator(.quantity)).map(\.lot.itemID) == ["3023", "973pb001", "3003", "3001"])
        #expect(rows.sorted(using: BrickLink.LotComparator(.itemID, order: .reverse)).map(\.lot.itemID)
            == ["3023", "3003", "3001", "973pb001"])
        #expect(rows.sorted(using: BrickLink.LotComparator(.status)).map(\.lot.status) == [.include, .include, .exclude, .extra])
        #expect(rows.sorted(using: BrickLink.LotComparator(.color)).map(\.lot.itemID) == ["3001", "3023", "3003", "973pb001"])
        // Ties keep inventory order.
        #expect(rows.sorted(using: BrickLink.LotComparator(.condition)).map(\.lot.itemID) == ["3001", "3023", "973pb001", "3003"])
        #expect(rows.map(\.index) == [0, 1, 2, 3])
    }

    @Test func differenceBase() {
        var changed = inventory
        changed.lots[0].quantity = 12
        changed.lots.append(lot("3004", name: "Brick 1 x 2"))
        let rows = changed.rows()
        #expect(rows.map(\.isChanged) == [true, false, false, false, false])
        #expect(rows[4].base == nil)
        #expect(BrickLink.LotField.quantityDiff.number(rows[0]) == 2)
        #expect(BrickLink.LotField.quantityOrig.number(rows[0]) == 10)

        var lot = rows[0].lot
        BrickLink.LotField.quantityDiff.setNumber(-3, on: &lot, base: rows[0].base)
        #expect(lot.quantity == 7)
    }

    @Test func statistics() {
        let stats = BrickLink.Inventory.Statistics(lots: inventory.lots)
        #expect(stats.lots == 3)
        #expect(stats.items == 14)
        #expect(abs(stats.value - 2.9) < 0.0001)
        #expect(stats.lotsWithoutWeight == 3 && stats.weight == 0)
        #expect(stats.incompleteLots == 3)
        #expect(BrickLink.Inventory.Statistics(lots: inventory.lots, includesExcluded: true).lots == 4)
    }
}
