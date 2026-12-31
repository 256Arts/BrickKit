import BrickCore
import Testing
@testable import BrickInventoryTools

// Shortened export headers, synthetic rows. For the published headers and field meanings see
// https://github.com/Ulef1005/brick-work/blob/59ef0dd/tests/test_bw_add.py#L385-L389
// https://github.com/Ulef1005/brick-work/blob/59ef0dd/tests/test_bw_add.py#L676-L677
// https://github.com/xyqshi/BrickFolio_Public/issues/25
// https://github.com/Ulef1005/brick-work/blob/HEAD/docs/how-to/migrate.md
@Suite struct BricksetImportTests {
    private func parse(_ csv: String, location: Int? = nil) throws -> BrickLink.CollectionImport {
        let rows = BrickLink.CSV.records(in: csv).rows
        return try #require(BrickLink.CollectionImport.brickset(header: rows[0], rows: rows.dropFirst(),
                                                               catalog: FormatFixtures.catalog(), locationColumn: location))
    }

    @Test func ownedSetsByVariantAndCondition() throws {
        let result = try parse("""
            SetID,Number,Variant,SetName,Pieces,OwnCount,WantCount,Own,Want,QtyOwned,QtyOwnedNew,QtyOwnedUsed,QtyWanted,UserNotes
            10,6020,1,Magic Shop,99,850,56,X,X,6,1,3,4,"Gift, 2020"
            11,6021,1,Wanted,10,800,10,,X,0,,,2,
            12,6022,1,Flagged,10,800,10,,,0,,,,
            34539,71038,19,Variant,5,5,5,X,,1,,,,
            """)
        let lots = result.lists.flatMap(\.lots)
        #expect(lots.map(\.itemID) == ["6020-1", "6020-1", "6020-1", "71038-19"])
        #expect(lots.map(\.quantity) == [1, 3, 2, 1])
        #expect(lots.map(\.collectionCondition) == [.new, .used, nil, nil])
        #expect(lots.allSatisfy { $0.itemTypeID == "S" && $0.remarks.isEmpty })
        #expect(lots.prefix(3).allSatisfy { $0.comments == "Gift, 2020" && $0.color?.id == 0 })
        #expect(lots.last?.itemName == "Variant")
        #expect(Set(lots.map(\.id)).count == 4)
        #expect(!result.requiresLooseConfirmation)
    }

    @Test func onlyLooseFiguresEvenWhenTotalIncludesSets() throws {
        let result = try parse("""
            MinifigNumber,MinifigName,MinifigCategory,SetCount,YearFrom,Status,Own,QtyOwned,QtyOwnedLoose,Want,,Flag2,UserNotes
            sw0001,Battle Droid,Star Wars,15,1999,,X,8,2,X,,A1,"  Keep\nseparate"
            sw0002,In sets,Star Wars,5,2000,,X,2,0,,,,
            sw0003,In sets,Star Wars,3,2001,,X,3,,,,,
            sw0004,Wanted,Star Wars,1,2002,,,0,0,X,,,
            """, location: 11)
        let lots = result.lists.flatMap(\.lots)
        #expect(lots.count == 1)
        let lot = try #require(lots.first)
        #expect(lot.item?.id == "sw0001" && lot.itemTypeID == "M")
        #expect(lot.quantity == 2 && lot.collectionCondition == nil)
        #expect(lot.comments == "  Keep\nseparate" && lot.remarks == "A1")
        #expect(!result.requiresLooseConfirmation)
    }

    @Test func totalAloneIsNotProofOfLooseOwnership() throws {
        let result = try parse("""
            MinifigNumber,Own,QtyOwned,Want
            sw0001,X,5,
            sw0002,,1,X
            """)
        #expect(result.requiresLooseConfirmation)
        #expect(result.lists.flatMap(\.lots).map(\.quantity) == [5])
    }

    @Test func invalidCountsNeverIncreaseStock() throws {
        let result = try parse("""
            SetID,Number,Variant,Own,QtyOwned,QtyOwnedNew,QtyOwnedUsed
            4,6020,1,X,2,2,1
            5,6020,1,X,-1,,
            6,6020,1,X,unknown,,
            7,6020,,X,1,,
            """)
        let lots = result.lists.flatMap(\.lots)
        #expect(lots.map(\.quantity) == [2])
        #expect(lots.first?.collectionCondition == nil)
        #expect(!result.warnings.isEmpty)
    }

    @Test func publicSetStatisticsAreNotStock() throws {
        // https://brickset.com/sets/year-2025/theme-City → https://brickset.com/exportscripts/sets/list
        let result = try parse("SetID,Number,Variant,SetName,Pieces,OwnCount,WantCount\n1,6020,1,Magic Shop,100,400,10")
        #expect(result.lists.isEmpty && !result.warnings.isEmpty)
        let ambiguous = try parse("MinifigNumber,QtyOwnedLoose,QtyOwnedLoose\nsw0001,2,20")
        #expect(ambiguous.lists.isEmpty && !ambiguous.warnings.isEmpty)
        #expect(BrickLink.CollectionImport.brickset(header: ["Number", "Name", "Quantity"], rows: [],
                                                   catalog: nil, locationColumn: nil) == nil)
    }
}
