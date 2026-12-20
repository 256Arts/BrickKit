import BrickCore
import BrickInventoryTools
import Foundation
import Testing

@Suite struct CollectionImportTests {
    @Test func repeatedImportsWarnWithoutCombiningOrMutatingStock() async throws {
        let text = "Part,Color,Quantity\n3001,4,3\n3001,4,7\n3001,0,1"
        let preview = await BrickLink.CollectionImport.preview(text: text, delimiter: ",", catalog: FormatFixtures.catalog())
        let result = try #require(preview)
        #expect(result.confirmedLists(acceptsLooseStock: false).isEmpty)
        let list = try #require(result.confirmedLists(acceptsLooseStock: true).first)
        #expect(list.inventory(currencyCode: "CAD").recordedPurpose == .collection)
        var lots = try #require(result.lists.first?.lots)
        #expect(result.possibleDuplicates() == 1)
        lots[0].collectionLocation = "Closet / Shelf 2"
        #expect(result.possibleDuplicates(in: lots) == 3)
        #expect(result.lists.first?.lots.map(\.quantity) == [3, 7, 1])
        #expect(result.lists.first?.lots.allSatisfy { $0.remarks.isEmpty } == true)
    }

    @Test func unmatchedSourceIDsSurviveLocalSaveAndCannotResolveAsBrickLink() async throws {
        // No local catalog at import. Both raw identifiers also exist in the destination,
        // but color 5 in Rebrickable must not silently become BrickLink red on reopen.
        let preview = await BrickLink.CollectionImport.preview(text: "Part,Color,Quantity\n3001,5,7", delimiter: ",", catalog: nil)
        let original = try #require(preview?.lists.first?.unmatched.first)
        let catalog = FormatFixtures.catalog()
        var inventory = BrickLink.Inventory(lots: [original])
        inventory.purpose = .collection
        let saved = try BrickLink.Inventory(bsx: inventory.bsxData(changelogID: 0), catalog: catalog)
        var reopened = try #require(saved.lots.first)
        #expect(reopened.isIncomplete && reopened.reference == original.reference)
        #expect(reopened.quantity == 7 && reopened.collectionCondition == nil)
        #expect(catalog.resolve(&reopened) == .failed)
        let decoder = JSONDecoder()
        decoder.userInfo[.brickLinkCatalog] = catalog
        let decoded = try decoder.decode(BrickLink.Lot.self, from: JSONEncoder().encode(original))
        #expect(decoded == original)
    }

    @Test func unterminatedQuotedFieldBlocksPartialImport() async throws {
        let preview = await BrickLink.CollectionImport.preview(text: "Part,Color,Quantity\n3001,4,1\n3001,4,\"5", delimiter: ",", catalog: nil)
        let result = try #require(preview)
        #expect(result.lists.isEmpty && !result.warnings.isEmpty)
    }

    @Test func unspecifiedCollectionConditionIsNotExportedAsNew() throws {
        var lot = BrickLink.Lot(reference: .unresolved(.init(itemTypeID: "P", itemID: "3001", colorID: 5)))
        lot.collectionCondition = nil
        var inventory = BrickLink.Inventory(lots: [lot])
        inventory.purpose = .collection
        let table = BrickLink.CSV.records(in: inventory.csv())
        let condition = try #require(table.rows.first?.firstIndex(of: "Condition"))
        #expect(table.rows[1][condition].isEmpty)
        inventory.purpose = .store
        #expect(BrickLink.CSV.records(in: inventory.csv()).rows[1][condition] == "N")
    }
}
