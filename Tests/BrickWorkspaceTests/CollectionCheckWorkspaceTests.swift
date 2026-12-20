import BrickWorkspace
import Foundation
import Testing

@MainActor struct CollectionCheckWorkspaceTests {
    private func lot(_ type: Character, _ id: String, color: UInt32, quantity: Int) -> BrickLink.Lot {
        var lot = BrickLink.Lot(reference: .unresolved(.init(itemTypeID: type, itemID: id, colorID: color)))
        lot.quantity = quantity
        return lot
    }

    @Test func checksOnlyLocalLooseStockWithoutOpeningOrWritingFiles() async throws {
        let folder = try TemporaryFolder()
        let workspace = try makeActionsWorkspace(folder)
        _ = await workspace.loadedCatalog()
        let part = lot("P", "3001", color: 5, quantity: 2)
        // The test catalog's 6020-1 contains four more red 3001s, but it is an intact set.
        let set = lot("S", "6020-1", color: 0, quantity: 1)
        let id = try await workspace.saveToLibrary(.init(lots: [set, part]), named: "Collection")
        let purchase = try await workspace.newInventory(named: "Purchase", purpose: .purchase)
        _ = try await workspace.newInventory(named: "Build", purpose: .build)
        let url = try #require(workspace.library.items.first { $0.id == id }?.url)
        let before = try Data(contentsOf: url)
        #expect(await workspace.localCollections() == [id])
        let check = try await workspace.checkBuild([lot("P", "3001", color: 5, quantity: 5)], against: id)
        #expect(check.pickCount == 2)
        #expect(check.missingCount == 3)
        await #expect(throws: (any Error).self) { try await workspace.checkBuild([part], against: purchase) }
        await #expect(throws: (any Error).self) { try await workspace.checkBuild([part], against: .brickLink(.store)) }
        #expect(workspace.openDocuments.isEmpty)
        #expect(try Data(contentsOf: url) == before)
    }

    @Test func usesUnsavedStockAndRejectsChangedPurpose() async throws {
        let folder = try TemporaryFolder()
        let workspace = try makeActionsWorkspace(folder)
        let id = try await workspace.newInventory(named: "Collection")
        let document = try await workspace.actions.document(id)
        document.autosaveDelay = nil
        document.undoManager.groupsByEvent = false
        let part = lot("P", "3001", color: 5, quantity: 8)
        document.modify("Add stock") { $0.lots = [part] }
        let revision = document.revision
        let check = try await workspace.checkBuild([lot("P", "3001", color: 5, quantity: 5)], against: id)
        #expect(check.pickCount == 5)
        #expect(document.revision == revision)
        #expect(document.inventory.lots == [part])
        #expect(document.hasUnsavedChanges)
        document.setPurpose(.store)
        #expect(await workspace.localCollections().isEmpty)
        await #expect(throws: (any Error).self) { try await workspace.checkBuild([part], against: id) }
    }

    @Test func legacyCollectionsUseInferredPurpose() throws {
        var stock = BrickLink.Inventory(lots: [lot("P", "3001", color: 5, quantity: 8)])
        #expect(try BrickLink.Inventory.purpose(ofBSX: stock.bsxData(changelogID: 0)) == .collection)
        stock.lots[0].lotID = 9
        #expect(try BrickLink.Inventory.purpose(ofBSX: stock.bsxData(changelogID: 0)) == .store)
    }
}
