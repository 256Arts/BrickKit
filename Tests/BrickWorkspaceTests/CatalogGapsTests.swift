import Foundation
import Testing
@testable import BrickWorkspace

@MainActor @Suite struct CatalogGapsTests {
    /// A loaded inventory's unresolved lots go to the gap filler; once the supplement has the item they resolve,
    /// without an undo step or unsaved changes.
    @Test func loadFillsGapsThenResolves() async throws {
        let folder = try TemporaryFolder()
        let supplement = CatalogSupplement(directory: folder.url.appending(path: "Supplement"))
        let asked = Asked()
        let workspace = try makeActionsWorkspace(folder, supplement: supplement) { lots, _ in
            await asked.record(lots.compactMap { if case let .unresolved(raw) = $0.reference { raw.itemID } else { nil } })
            try? supplement.store([.init(typeID: "P", id: "99999", name: "New Part", weight: 0.5)])
        }
        try await workspace.account.signIn(["key": "secret"])
        var raw = BrickLink.RawReference(itemTypeID: "P", itemID: "99999", colorID: 5)
        raw.itemName = "New Part"
        let inventory = BrickLink.Inventory(lots: [BrickLink.Lot(reference: .unresolved(raw)),
                                                   BrickLink.Lot(reference: .unresolved(.init(itemTypeID: "P", itemID: "3001", colorID: 5)))],
                                            currencyCode: "USD")
        let id = try await workspace.saveToLibrary(inventory, named: "Imported")
        let document = try #require(workspace.document(for: id))

        for _ in 0..<200 where document.inventory.lots.first?.reference.isResolved != true {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(await asked.itemIDs == ["99999"]) // 3001 resolved on load
        #expect(document.inventory.lots.allSatisfy { $0.reference.isResolved })
        #expect(document.inventory.lots[0].reference.item?.name == "New Part")
        #expect(!document.hasUnsavedChanges && !document.canUndo)
    }

    @Test func signedOutNeverAsks() async throws {
        let folder = try TemporaryFolder()
        let asked = Asked()
        let workspace = try makeActionsWorkspace(folder) { lots, _ in await asked.record(lots.map { _ in "" }) }
        let inventory = BrickLink.Inventory(lots: [BrickLink.Lot(reference: .unresolved(.init(itemTypeID: "P", itemID: "99999", colorID: 5)))],
                                            currencyCode: "USD")
        let id = try await workspace.saveToLibrary(inventory, named: "Imported")
        let document = try #require(workspace.document(for: id))
        for _ in 0..<100 where document.state != .ready { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(await asked.itemIDs.isEmpty)
    }
}

private actor Asked {
    var itemIDs: [String] = []
    func record(_ ids: [String]) { itemIDs += ids }
}
