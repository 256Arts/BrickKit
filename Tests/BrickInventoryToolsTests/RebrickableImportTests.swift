import BrickCore
import BrickInventoryTools
import Testing

@Suite struct RebrickableImportTests {
    typealias Import = BrickLink.CollectionImport

    // Header fixtures; row values use the small catalog in FormatFixtures.
    // https://github.com/Xaxis/brickworks/blob/05af7aa78893c3b39bec1c58539917b3d7d7f0c1/tests/fixtures/lists/rebrickable_sets.csv
    @Test func setsStayIntactAcrossDifferentInventoryVersions() async throws {
        let text = """
        Set Number,Quantity,Includes Spares,Inventory ID
        6020-1,2,True,123
        6020-1,1,False,456
        """
        let preview = await Import.preview(text: text, delimiter: ",", catalog: FormatFixtures.catalog())
        let result = try #require(preview)
        #expect(!result.requiresLooseConfirmation)
        #expect(result.lists.map(\.name) == [""])
        let list = try #require(result.lists.first)
        #expect(list.unmatched.isEmpty)
        #expect(list.lots.map(\.quantity) == [2, 1])
        #expect(list.lots.allSatisfy { $0.itemTypeID == "S" && $0.itemID == "6020-1" && $0.colorID == 0 })
        #expect(list.lots.allSatisfy { $0.collectionCondition == nil && $0.status == .include })
    }

    // https://github.com/wendehals/bricks-cli/blob/2b8cea5dc1fdd4fdc5fb40a26c1bf0773ca1937c/services/test_resources/rebrickable_parts_test-list.csv
    @Test func partListNeedsConfirmationAndMapsBlackNotNoColor() async throws {
        let text = "Part,Color,Quantity\r\n3001,0,5\r\n3001,4,10\r\n"
        let preview = await Import.preview(text: text, delimiter: ",", catalog: FormatFixtures.catalog())
        let result = try #require(preview)
        #expect(result.requiresLooseConfirmation)
        let list = try #require(result.lists.first)
        #expect(list.unmatched.isEmpty)
        #expect(list.lots.map(\.colorID) == [11, 5])
        #expect(list.lots.map(\.quantity) == [5, 10])
        #expect(list.lots.allSatisfy { $0.itemTypeID == "P" && $0.collectionCondition == nil })
    }

    // https://github.com/BIueMan/Lego-Art-Generator/blob/da0e8daab57de9e69e60f12569c5faa261b6e163/Data/LegoArtSets/rebrickable_parts_31203-1-world-map.csv
    @Test func setBreakdownStillRequiresExplicitLooseChoice() async throws {
        let text = "Part,Color,Quantity,Is Spare\n3001,4,5,False\n3001,4,1,True"
        let preview = await Import.preview(text: text, delimiter: ",", catalog: FormatFixtures.catalog())
        let result = try #require(preview)
        #expect(result.requiresLooseConfirmation)
        #expect(result.lists.first?.lots.map(\.status) == [.include, .extra])
    }

    @Test func explicitlyChosenListAndLocationAreIndependent() async throws {
        let text = """
        Set Number,Quantity,Includes Spares,Inventory ID
        6020-1,3,True,123
        6020-1,4,False,456
        6020-1,5,True,789
        """
        let catalog = FormatFixtures.catalog()
        let plain = await Import.preview(text: text, delimiter: ",", catalog: catalog)
        #expect(plain?.lists.first?.lots.map(\.remarks) == ["", "", ""])
        // Arbitrary explicit user choices, not automatic interpretations of these columns.
        let grouped = await Import.preview(text: text, delimiter: ",", catalog: catalog, locationColumn: 3, listColumn: 2)
        let result = try #require(grouped)
        #expect(!result.requiresLooseConfirmation)
        #expect(result.lists.map(\.name) == ["True", "False"])
        #expect(result.lists.first?.lots.map(\.remarks) == ["123", "789"])
        #expect(result.lists.last?.lots.map(\.quantity) == [4])
    }

    @Test func missesKeepBothOriginalIDsAndMalformedQuantitiesNeverInventStock() async throws {
        let text = """
        Part,Color,Quantity
        3001pr0001,4,2
        3001,1,3
        3001,-1,4
        3001,,5
        ,4,2
        3001,4,-2
        3001,4,0
        3001,4,1.5
        3001,4,99999999999999999999
        3001,4
        """
        let preview = await Import.preview(text: text, delimiter: ",", catalog: FormatFixtures.catalog())
        let result = try #require(preview)
        let list = try #require(result.lists.first)
        #expect(!result.warnings.isEmpty)
        #expect(list.lots == list.unmatched)
        #expect(list.unmatched.map(\.quantity) == [2, 3, 4, 5])
        #expect(list.unmatched.first?.itemID == "3001pr0001")
        #expect(list.unmatched.map(\.colorID) == [4, 1, BrickLink.Color.invalidID, BrickLink.Color.invalidID])
        #expect(list.unmatched.map(\.colorName) == ["", "", "-1", ""])
        #expect(list.unmatched.allSatisfy { $0.reference.raw.sourceCatalog == result.title })
    }

    @Test func genericSpreadsheetsAreNotRebrickableLists() async {
        for text in ["Set Number,Quantity\n6020-1,1", "Item ID,Color,Quantity\n3001,5,1", "Part,Color,Color,Quantity\n3001,4,0,3"] {
            let preview = await Import.preview(text: text, delimiter: ",", catalog: nil)
            #expect(preview == nil)
        }
    }
}
