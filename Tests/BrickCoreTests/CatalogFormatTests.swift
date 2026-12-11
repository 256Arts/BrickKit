import Foundation
import Testing
@testable import BrickCore

/// A small catalog: two colors, one category, part and set types, a brick in two colors and a set made of it.
func makeSampleWriter() throws -> CatalogWriter {
    var w = CatalogWriter(generationDate: Date(timeIntervalSince1970: 1_800_000_000))
    w.latestChangelogID = 42
    w.xmlWorkarounds = [.groupedOrderQuantities]
    w.colors = [
        BrickLink.Color(id: 0, name: "(Not Applicable)", rgb: nil, type: []),
        BrickLink.Color(id: 5, name: "Red", rgb: .init(red: 201, green: 26, blue: 9), type: .solid, ldrawID: 4, popularity: 0.9,
                        yearReleased: 1949, yearLastProduced: 2026),
        BrickLink.Color(id: 11, name: "Black", rgb: .init(red: 33, green: 33, blue: 33), type: .solid, ldrawID: 0),
    ]
    w.categories = [BrickLink.Category(id: 5, name: "Brick", yearReleased: 1949, inventoryItemTypeIndexes: [1])]
    w.itemTypes = [
        BrickLink.ItemType(code: UInt8(ascii: "P"), name: "Part", hasInventories: false, hasColors: true, hasWeight: true,
                           hasSubConditions: false, categoryIndexes: [0]),
        BrickLink.ItemType(code: UInt8(ascii: "S"), name: "Set", hasInventories: true, hasColors: false, hasWeight: true,
                           hasSubConditions: true, categoryIndexes: [0]),
    ]
    w.itemChangelog = [BrickLink.ItemChangeLogEntry(id: 41, julianDay: 2_460_000, fromItemTypeAndID: "P3001old", toItemTypeAndID: "P3001")]
    w.colorChangelog = [BrickLink.ColorChangeLogEntry(id: 42, julianDay: 2_460_001, fromColorID: 12, toColorID: 11)]
    w.relationships = [BrickLink.Relationship(id: 1, name: "Pair", count: 1)]
    w.relationshipMatches = [BrickLink.CatalogRelationshipMatch(id: 7, relationshipID: 1, itemIndexes: [0, 1])]
    try w.append(BrickLink.CatalogItem(
        id: "3001", name: "Brick 2 x 4", itemTypeIndex: 0, defaultColorIndex: 1, weight: 2.32, yearReleased: 1976,
        yearLastProduced: 2026, categoryIndexes: [0], knownColorIndexes: [1, 2],
        appearsIn: [.init(colorIndex: 1, entries: [(2, 2)]), .init(colorIndex: 2, entries: [(1, 2)])],
        relationshipMatchIDs: [7], dimensions: [.init(x: 2, y: 4, z: 0, offset: 6, length: 5)],
        pccs: [.init(code: 300121, colorIndex: 1), .init(code: 300126, colorIndex: 2)], alternateIDs: "3001old"))
    try w.append(BrickLink.CatalogItem(id: "3020", name: "Plate 2 x 4", itemTypeIndex: 0, categoryIndexes: [0], knownColorIndexes: [2],
                                       relationshipMatchIDs: [7]))
    try w.append(BrickLink.CatalogItem(
        id: "6020-1", name: "Magic Shop", itemTypeIndex: 1, yearReleased: 1993, categoryIndexes: [0],
        consistsOf: [.init(quantity: 2, itemIndex: 0, colorIndex: 1), .init(quantity: 1, itemIndex: 0, colorIndex: 2, isExtra: true,
                                                                            isAlternate: true, alternateID: 3, isCounterPart: true)]))
    return w
}

@Suite struct CatalogFormatTests {
    let dir: URL = {
        let d = FileManager.default.temporaryDirectory.appending(path: "BrickCoreTests-\(UUID())")
        try! FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    func sample() throws -> BrickLink.Catalog {
        let url = dir.appending(path: BrickLink.Catalog.fileName)
        try makeSampleWriter().write(to: url)
        return try BrickLink.Catalog(contentsOf: url)
    }

    @Test func roundTripsCatalogData() throws {
        let c = try sample()
        #expect(c.generationDate == Date(timeIntervalSince1970: 1_800_000_000))
        #expect(c.latestChangelogID == 42 && c.xmlWorkarounds == [.groupedOrderQuantities])
        #expect(c.colors.map(\.name) == ["(Not Applicable)", "Red", "Black"])
        #expect(c.colors.map(\.index) == [0, 1, 2])
        let red = try #require(c.color(id: 5))
        #expect(red.rgb == .init(red: 201, green: 26, blue: 9) && red.type == .solid && red.ldrawID == 4)
        #expect(red.popularity == 0.9 && red.yearReleased == 1949 && red.yearLastProduced == 2026)
        #expect(c.color(id: 0)?.rgb == nil && c.color(id: 0)?.popularity == 0)
        #expect(c.color(ldrawID: 0)?.id == 11)
        #expect(c.category(id: 5)?.hasInventories(itemTypeIndex: 1) == true)
        #expect(c.category(id: 5)?.hasInventories(itemTypeIndex: 0) == false)
        #expect(c.itemType(id: "S")?.hasSubConditions == true && c.itemType(id: "P")?.hasColors == true)
        #expect(c.itemChanges(fromItemTypeAndID: "P3001old").first?.toItemID == "3001")
        #expect(c.colorChangelog.first?.toColorID == 11)
        #expect(c.relationshipMatch(id: 7).map { Array($0.itemIndexes) } == [0, 1])
    }

    @Test func roundTripsItems() throws {
        let c = try sample()
        #expect(c.items.count == 3)
        let brick = try #require(c.item(typeID: "P", id: "3001"))
        #expect(brick.name == "Brick 2 x 4" && brick.itemTypeAndID == "P3001")
        #expect(brick.defaultColor?.id == 5 && brick.category?.name == "Brick")
        #expect(abs(brick.weight - 2.32) < 0.001)
        #expect(brick.yearReleased == 1976 && brick.yearLastProduced == 2026)
        #expect(brick.knownColors.map(\.id) == [5, 11])
        #expect(brick.appearsIn().map(\.colorIndex) == [1, 2])
        #expect(brick.appearsIn(colorIndex: 2).first?.entries.first?.itemIndex == 2)
        #expect(brick.color(forPCC: 300126)?.id == 11 && brick.color(forPCC: 1) == nil)
        #expect(brick.dimensions.first == .init(x: 2, y: 4, z: 0, offset: 6, length: 5))
        #expect(brick.alternateIDs == "3001old")
        #expect(brick.relationshipMatches.map(\.id) == [7])

        let set = try #require(c.item(typeID: "S", id: "6020-1"))
        #expect(set.knownColors.map(\.id) == [0]) // colorless type
        #expect(set.yearLastProduced == 1993) // no end year = release year
        #expect(Array(set.consistsOf) == [.init(quantity: 2, itemIndex: 0, colorIndex: 1),
                                          .init(quantity: 1, itemIndex: 0, colorIndex: 2, isExtra: true, isAlternate: true,
                                                alternateID: 3, isCounterPart: true)])
        #expect(c.item(typeID: "P", id: "300") == nil && c.item(typeID: "P", id: "30010") == nil)
        #expect(c.item(typeID: "M", id: "3001") == nil)
    }

    @Test func writerRequiresSortedItems() throws {
        var w = try makeSampleWriter()
        #expect(throws: BrickLink.CatalogError.self) {
            try w.append(BrickLink.CatalogItem(id: "3001", name: "Duplicate", itemTypeIndex: 0))
        }
    }

    @Test func rejectsDamagedFiles() throws {
        let url = dir.appending(path: "bad")
        try Data(repeating: 0x41, count: 64).write(to: url)
        #expect { try BrickLink.Catalog(contentsOf: url) } throws: { "\($0)".contains("magic") }
        let data = try makeSampleWriter().data()
        try data.prefix(data.count / 2).write(to: url)
        #expect(throws: BrickLink.CatalogError.self) { try BrickLink.Catalog(contentsOf: url) }
    }

    @Test func searchIndexFindsItems() throws {
        let c = try sample()
        let index = BrickLink.CatalogIndex(catalog: c)
        #expect(index.search(.init(text: "brick"))?.items.map(\.id) == ["3001"])
        #expect(index.search(.init(text: "2 x 4", order: .name))?.items.map(\.id) == ["3001", "3020"])
        #expect(index.search(.init(text: "300126"))?.pccColorIndexes == [0: 2])
        #expect(index.search(.init(requiresInventory: true))?.items.map(\.id) == ["6020-1"])
    }

    @Test func searchTextTerms() throws {
        let index = BrickLink.CatalogIndex(catalog: try sample())
        func ids(_ text: String, order: BrickLink.ItemOrder = .id) -> [String]? {
            index.search(.init(text: text, order: order))?.items.map(\.id)
        }
        #expect(ids("") == ["3001", "3020", "6020-1"])
        #expect(ids("x 4 -plate") == ["3001"])
        #expect(ids(#""2 x 4""#) == ["3001", "3020"])
        #expect(ids(#""x 2""#) == [])
        #expect(ids("3001old") == ["3001"])  // alternate ids
        #expect(ids("rick") == [])          // words match from their start
        #expect(ids("id:30") == ["3001", "3020"])
        #expect(ids("id=3020") == ["3020"])
        #expect(ids("name:30") == [])
        #expect(ids("year:1993") == ["6020-1"])
        #expect(ids("year:1970-1980") == ["3001"])
        #expect(ids("year>=1980") == ["6020-1"])
        #expect(ids("-year:1993") == ["3001", "3020"])
        #expect(ids("year:soon") == ["3001", "3020", "6020-1"])
        #expect(ids("", order: .yearReleased) == ["3001", "6020-1", "3020"])
        #expect(ids("", order: .name) == ["3001", "6020-1", "3020"])
        // An exact id comes first; so does an item a part color code finds.
        #expect(ids("3020 -magic", order: .name) == ["3020"])
        #expect(ids("magic") == ["6020-1"])
        let code = try #require(index.search(.init(text: "300121 brick")))
        #expect(code.items.map(\.id) == ["3001"] && code.pccColorIndexes == [0: 1])
        #expect(index.partColorCode(300126)?.color.id == 11 && index.partColorCode(1) == nil)
    }

    @Test func searchFilters() throws {
        let c = try sample()
        let index = BrickLink.CatalogIndex(catalog: c)
        func ids(_ query: BrickLink.ItemQuery) -> [String]? { index.search(query)?.items.map(\.id) }
        #expect(ids(.init(itemTypeIndex: 1)) == ["6020-1"])
        #expect(ids(.init(categoryIndex: 0)) == ["3001", "3020", "6020-1"])
        #expect(ids(.init(colorIndex: 1)) == ["3001"])
        #expect(ids(.init(colorIndex: 2)) == ["3001", "3020"])
        #expect(ids(.init(colorIndex: 0)) == ["6020-1"]) // (Not Applicable): items without colors
        #expect(ids(.init(minYear: 1980)) == ["6020-1"])
        #expect(ids(.init(maxYear: 1980)) == ["3001"])
    }

    @Test func colorsForPickersAndLots() throws {
        let c = try sample()
        #expect(c.colors.sorted(by: .name).map(\.id) == [0, 11, 5])
        #expect(c.colors.sorted(by: .popularity).first?.id == 5)
        #expect(c.colors.sorted(by: .hue).map(\.id) == [5, 11, 0])
        #expect(c.color(id: 11)?.hsv.hue == -1 && c.color(id: 0)?.hsv.hue == -1)
        let red = try #require(c.color(id: 5)?.hsv)
        #expect(abs(red.hue - 5.3125) < 0.001 && abs(red.value - 201.0 / 255) < 0.001)
        let brick = try #require(c.item(typeID: "P", id: "3001")), set = try #require(c.item(typeID: "S", id: "6020-1"))
        #expect(brick.lotColor(preferring: c.color(id: 11))?.id == 11)
        #expect(brick.lotColor(preferring: nil)?.id == 5)
        #expect(brick.lotColor(preferring: c.color(id: 0))?.id == 5)
        #expect(set.lotColor(preferring: c.color(id: 5))?.id == 0)
    }
}
