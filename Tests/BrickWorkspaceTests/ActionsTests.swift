import Foundation
import Testing
@testable import BrickWorkspace

/// A workspace over a small catalog: a minifigure, two bricks and a set made of them.
@MainActor
func makeActionsWorkspace(_ folder: TemporaryFolder, catalog: Bool = true, supplement: CatalogSupplement? = nil,
                           catalogGaps: Workspace.CatalogGapFiller? = nil) throws -> Workspace {
    let database = folder.url.appending(path: "DB")
    try FileManager.default.createDirectory(at: database, withIntermediateDirectories: true)
    if catalog { try testCatalogWriter().write(to: database.appending(path: BrickLink.Catalog.fileName)) }
    let store = CatalogStore(source: NoCatalogSource(), directory: database, supplement: supplement)
    let defaults = UserDefaults(suiteName: "ActionsTests-\(UUID().uuidString)")!
    let workspace = Workspace(catalog: store, library: Library(folderURL: folder.url.appending(path: "Library")),
                              recents: RecentFiles(defaults: defaults),
                              account: BrickLinkAccount(service: StubAccountService(), credentials: BrickLink.InMemoryCredentialStore(),
                                                        orderCacheURL: nil),
                              pictures: BrickLink.PictureCache(directory: nil),
                              brickLinkFolderURL: folder.url.appending(path: "BrickLink"), catalogGaps: catalogGaps)
    store.start()
    return workspace
}

private func testCatalogWriter() -> CatalogWriter {
    var w = CatalogWriter(generationDate: Date(timeIntervalSince1970: 1_800_000_000))
    w.colors = [
        BrickLink.Color(id: 0, name: "(Not Applicable)", rgb: nil, type: []),
        BrickLink.Color(id: 5, name: "Red", rgb: BrickLink.RGBA(red: 200, green: 0, blue: 0), type: .solid),
        BrickLink.Color(id: 11, name: "Black", rgb: BrickLink.RGBA(red: 0, green: 0, blue: 0), type: .solid),
    ]
    w.categories = [BrickLink.Category(id: 1, name: "Brick"), BrickLink.Category(id: 65, name: "Star Wars")]
    w.itemTypes = [
        BrickLink.ItemType(code: UInt8(ascii: "M"), name: "Minifigure", hasInventories: true, hasColors: false, hasWeight: true,
                           hasSubConditions: false, categoryIndexes: [1]),
        BrickLink.ItemType(code: UInt8(ascii: "P"), name: "Part", hasInventories: false, hasColors: true, hasWeight: true,
                           hasSubConditions: false, categoryIndexes: [0]),
        BrickLink.ItemType(code: UInt8(ascii: "S"), name: "Set", hasInventories: true, hasColors: false, hasWeight: true,
                           hasSubConditions: true, categoryIndexes: [0, 1]),
    ]
    try! w.append(BrickLink.CatalogItem(id: "sw0001", name: "Battle Droid", itemTypeIndex: 0, categoryIndexes: [1]))
    try! w.append(BrickLink.CatalogItem(id: "3001", name: "Brick 2 x 4", itemTypeIndex: 1, defaultColorIndex: 2, weight: 2.32,
                                        yearReleased: 1958, categoryIndexes: [0], knownColorIndexes: [1, 2],
                                        pccs: [BrickLink.PCC(code: 300121, colorIndex: 1)]))
    try! w.append(BrickLink.CatalogItem(id: "3003", name: "Brick 2 x 2", itemTypeIndex: 1, defaultColorIndex: 2, weight: 1.2,
                                        yearReleased: 1958, categoryIndexes: [0], knownColorIndexes: [2]))
    try! w.append(BrickLink.CatalogItem(id: "6020-1", name: "Magic Shop", itemTypeIndex: 2, weight: 300, yearReleased: 1993,
                                        categoryIndexes: [0], consistsOf: [
                                            BrickLink.ConsistsOf(quantity: 4, itemIndex: 1, colorIndex: 1),
                                            BrickLink.ConsistsOf(quantity: 2, itemIndex: 2, colorIndex: 2),
                                            BrickLink.ConsistsOf(quantity: 1, itemIndex: 1, colorIndex: 1, isExtra: true),
                                        ]))
    return w
}

@MainActor @Suite struct ActionsTests {
    /// Creates an inventory whose document records undo steps outside an event loop and doesn't autosave.
    func newInventory(_ workspace: Workspace, named name: String = "Parts") async throws -> InventoryID {
        let summary = try await workspace.actions.createInventory(named: name, currencyCode: "usd")
        let id = try #require(summary.inventoryID)
        let document = try #require(workspace.document(for: id))
        document.undoManager.groupsByEvent = false
        document.autosaveDelay = nil
        return id
    }

    @Test func createListShowAndFind() async throws {
        let folder = try TemporaryFolder()
        let workspace = try makeActionsWorkspace(folder)
        let actions = workspace.actions
        let id = try await newInventory(workspace, named: "Bricks")
        #expect(id == .library("Bricks.bsx"))

        let list = await actions.listInventories()
        #expect(list.map(\.id) == ["library:Bricks.bsx"])
        #expect(list[0].kind == .library)
        #expect(try await actions.inventoryID(named: "bricks") == id)
        #expect(try await actions.inventoryID(named: "library:Bricks.bsx") == id)
        await #expect(throws: ActionError.inventoryNotFound("Nope")) { try await actions.inventoryID(named: "Nope") }

        try await actions.showInventory(id)
        #expect(workspace.requestedInventory == id)
        await #expect(throws: ActionError.self) { try await actions.showInventory(.library("Missing.bsx")) }
    }

    @Test func addLotsIsOneUndoStepAndSaves() async throws {
        let folder = try TemporaryFolder()
        let workspace = try makeActionsWorkspace(folder)
        let actions = workspace.actions
        let id = try await newInventory(workspace)

        let result = try await actions.addLots([
            NewLot(item: ItemReference(id: "3001", itemType: "P"), values: LotChanges(color: .name("red"), quantity: 4, price: 0.1)),
            NewLot(item: ItemReference(typeAndID: "P3003"), values: LotChanges(condition: .used, remarks: "A1")),
            NewLot(item: ItemReference(id: "sw0001")),
        ], to: id)
        #expect(result.changedLots == 3)
        #expect(result.undoName == "Add Lots")
        #expect(result.lots.map(\.itemID) == ["3001", "3003", "sw0001"])
        #expect(result.lots[0].colorName == "Red")
        #expect(result.lots[0].quantity == 4)
        #expect(result.lots[1].colorName == "Black") // the item's default color
        #expect(result.lots[1].condition == "used")
        #expect(result.lots[2].colorID == 0)
        #expect(result.inventory.lots == 3)

        let document = try #require(workspace.openDocument(for: id))
        #expect(!document.hasUnsavedChanges)
        let saved = try BrickLink.Inventory(bsx: Data(contentsOf: document.fileURL), catalog: nil)
        #expect(saved.lots.count == 3)

        document.undo()
        #expect(document.inventory.lots.isEmpty)

        await #expect(throws: ActionError.itemNotFound(id: "9999", itemType: nil)) {
            try await actions.addLots([NewLot(item: ItemReference(id: "9999"))], to: id)
        }
        await #expect(throws: ActionError.colorNotFound("Plaid")) {
            try await actions.addLots([NewLot(item: ItemReference(id: "3001"), values: LotChanges(color: .name("Plaid")))], to: id)
        }
        await #expect(throws: ActionError.self) {
            try await actions.addLots([NewLot(item: ItemReference(id: "3001"), values: LotChanges(sale: 150))], to: id)
        }
        #expect(document.inventory.lots.isEmpty)
    }

    @Test func editAndRemoveByIndex() async throws {
        let folder = try TemporaryFolder()
        let workspace = try makeActionsWorkspace(folder)
        let actions = workspace.actions
        let id = try await newInventory(workspace)
        _ = try await actions.addLots([
            NewLot(item: ItemReference(id: "3001"), values: LotChanges(color: .id(5), quantity: 2, price: 1)),
            NewLot(item: ItemReference(id: "3003"), values: LotChanges(quantity: 5, price: 2)),
        ], to: id)
        let document = try #require(workspace.openDocument(for: id))

        var changes = LotChanges(condition: .used, remarks: "Bin 4")
        changes.adjustments = [.init(field: .price, operation: .percent(by: 10))]
        let edited = try await actions.editLots(at: [0, 1], in: id, changes: changes)
        #expect(edited.lots.map(\.condition) == ["used", "used"])
        #expect(edited.lots.map(\.price) == [1.1, 2.2])
        #expect(edited.lots.map(\.remarks) == ["Bin 4", "Bin 4"])
        #expect(document.undoActionName == "Edit Lots")

        _ = try await actions.editLots(at: [1], in: id, changes: LotChanges(item: ItemReference(id: "3001"), color: .name("Red")))
        #expect(document.inventory.lots[1].itemID == "3001")
        #expect(document.inventory.lots[1].colorID == 5)

        // Nothing changes when one lot would go out of range.
        await #expect(throws: BrickLink.InventoryEditError.self) {
            try await actions.editLots(at: [0, 1], in: id, changes: LotChanges(adjustments: [.init(field: .have, operation: .add(amount: -3))]))
        }
        #expect(document.inventory.lots.map(\.quantity) == [2, 5])
        await #expect(throws: ActionError.lotNotFound(index: 7)) {
            try await actions.removeLots(at: [7], from: id)
        }

        let removed = try await actions.removeLots(at: [0], from: id)
        #expect(removed.changedLots == 1)
        #expect(removed.inventory.lots == 1)
        #expect(document.undoActionName == "Delete Lot")
        #expect(try await actions.undo(id) == "Delete Lot")
        #expect(document.inventory.lots.count == 2)
    }

    @Test func readsPagesAndFilters() async throws {
        let folder = try TemporaryFolder()
        let workspace = try makeActionsWorkspace(folder)
        let actions = workspace.actions
        let id = try await newInventory(workspace)
        _ = try await actions.addLots((1 ... 5).map { NewLot(item: ItemReference(id: $0 == 3 ? "3003" : "3001"),
                                                            values: LotChanges(quantity: $0)) }, to: id)

        let first = try await actions.lots(in: id, limit: 2)
        #expect(first.matchingLots == 5)
        #expect(first.lots.map(\.index) == [0, 1])
        #expect(first.nextOffset == 2)
        let last = try await actions.lots(in: id, offset: 4, limit: 2)
        #expect(last.lots.map(\.quantity) == [5])
        #expect(last.nextOffset == nil)

        let filtered = try await actions.lots(in: id, filter: "3003")
        #expect(filtered.lots.map(\.index) == [2])
        await #expect(throws: ActionError.self) { try await actions.lots(in: id, limit: 0) }
    }

    @Test func catalogSearchAndLookup() async throws {
        let folder = try TemporaryFolder()
        let workspace = try makeActionsWorkspace(folder)
        let actions = workspace.actions

        let bricks = try await actions.catalogQuery(CatalogQuery(text: "brick"))
        #expect(bricks.items.map(\.itemTypeAndID) == ["P3001", "P3003"])
        let limited = try await actions.catalogQuery(CatalogQuery(text: "brick", limit: 1))
        #expect(limited.items.count == 1)
        #expect(limited.matchingItems == 2)
        let sets = try await actions.catalogQuery(CatalogQuery(itemType: "Set"))
        #expect(sets.items.map(\.id) == ["6020-1"])
        #expect(sets.items[0].hasPartInventory)
        let red = try await actions.catalogQuery(CatalogQuery(color: .name("Red")))
        #expect(red.items.map(\.id) == ["3001"])
        let byCode = try await actions.catalogQuery(CatalogQuery(text: "300121"))
        #expect(byCode.items.first?.colorName == "Red")
        let starWars = try await actions.catalogQuery(CatalogQuery(categoryID: 65))
        #expect(starWars.items.map(\.id).contains("sw0001"))

        let items = try await actions.catalogItems(["P3001", "S6020-1", "P9999"])
        #expect(items.map(\.itemTypeAndID) == ["P3001", "S6020-1"])

        let schema = try await actions.catalogSchema(relationships: false)
        #expect(schema.itemTypes.map(\.id) == ["M", "P", "S"])
        #expect(schema.colors?.first { $0.id == 5 }?.rgb == "#C80000")
        #expect(schema.relationships == nil)
    }

    @Test func withoutCatalog() async throws {
        let folder = try TemporaryFolder()
        let workspace = try makeActionsWorkspace(folder, catalog: false)
        await #expect(throws: ActionError.catalogUnavailable) { try await workspace.actions.catalogQuery(CatalogQuery(text: "x")) }
        await #expect(throws: ActionError.catalogUnavailable) { try await workspace.actions.catalog() }
    }

    @Test func partsOutIntoNewAndExistingInventories() async throws {
        let folder = try TemporaryFolder()
        let workspace = try makeActionsWorkspace(folder)
        let actions = workspace.actions

        let summary = try await actions.importPartInventory(ItemReference(id: "6020-1"), quantity: 2)
        #expect(summary.title == "2 × 6020-1 Magic Shop")
        let id = try #require(summary.inventoryID)
        let page = try await actions.lots(in: id)
        #expect(page.lots.reduce(0) { $0 + $1.quantity } == 14)
        #expect(page.lots.contains { $0.status == "extra" })

        let without = try await actions.importPartInventory(ItemReference(id: "6020-1"), extraParts: .exclude, named: "No Extras")
        let lots = try await actions.lots(in: try #require(without.inventoryID)).lots
        #expect(lots.reduce(0) { $0 + $1.quantity } == 6)

        let target = try await newInventory(workspace, named: "Target")
        _ = try await actions.importPartInventory(ItemReference(id: "6020-1"), extraParts: .exclude, into: target)
        _ = try await actions.importPartInventory(ItemReference(id: "6020-1"), extraParts: .exclude, into: target)
        let combined = try await actions.lots(in: target).lots
        #expect(combined.map(\.quantity).sorted() == [4, 8])

        await #expect(throws: ActionError.noPartInventory(item: "Brick 2 x 4")) {
            try await actions.importPartInventory(ItemReference(id: "3001"))
        }
    }

    @Test func importsAndExportsBrickLinkXML() async throws {
        let folder = try TemporaryFolder()
        let workspace = try makeActionsWorkspace(folder)
        let actions = workspace.actions
        let xml = """
        <INVENTORY>
        <ITEM><ITEMTYPE>P</ITEMTYPE><ITEMID>3001</ITEMID><COLOR>5</COLOR><QTY>3</QTY><PRICE>0.25</PRICE></ITEM>
        <ITEM><ITEMTYPE>P</ITEMTYPE><ITEMID>nope</ITEMID><COLOR>5</COLOR><QTY>1</QTY></ITEM>
        </INVENTORY>
        """
        let imported = try await actions.importBrickLinkXML(Data(xml.utf8), named: "Upload")
        #expect(imported.lots == 2)
        #expect(imported.incompleteLots == 1)
        let id = try #require(imported.inventory.inventoryID)

        let export = try await actions.brickLinkXML(id)
        #expect(export.lots == 1)
        #expect(export.skippedLots == 1)
        #expect(export.xml.contains("<ITEMID>3001</ITEMID>"))

        let url = folder.url.appending(path: "upload.xml")
        try await actions.exportBrickLinkXML(id, to: url)
        #expect(try String(contentsOf: url, encoding: .utf8) == export.xml)

        let copy = folder.url.appending(path: "copy.bsx")
        try await actions.saveInventory(id, to: copy)
        #expect(try BrickLink.Inventory(bsx: Data(contentsOf: copy), catalog: nil).lots.count == 2)

        await #expect(throws: ActionError.self) { try await actions.importBrickLinkXML(Data("not xml".utf8), named: "Bad") }
    }

    @Test func opensFiles() async throws {
        let folder = try TemporaryFolder()
        let workspace = try makeActionsWorkspace(folder)
        let outside = folder.url.appending(path: "Order.bsx")
        try fixture("imported.bsx").write(to: outside)
        let opened = try await workspace.actions.openFile(at: outside)
        #expect(opened.kind == .recent)
        #expect(opened.title == "Order")
        #expect((opened.lots ?? 0) > 0)
        await #expect(throws: ActionError.self) { try await workspace.actions.openFile(at: folder.url.appending(path: "x.png")) }
    }

    @Test func priceGuideErrorsArePerEntry() async throws {
        let folder = try TemporaryFolder()
        let workspace = try makeActionsWorkspace(folder)
        let results = try await workspace.actions.priceGuides([
            PriceGuideRequest(item: ItemReference(id: "9999")),
            PriceGuideRequest(item: ItemReference(id: "3001"), color: .id(5)),
        ], timeout: .seconds(5))
        #expect(results.count == 2)
        #expect(results[0].error != nil)
        #expect(results[0].priceGuide == nil)
        #expect(results[1].itemName == "Brick 2 x 4")
        #expect(results[1].colorName == "Red")
        // There's no price guide provider here: an error, unless a guide is already cached on this Mac.
        #expect((results[1].error == nil) == (results[1].priceGuide != nil))
    }

    @Test func errorsReadWell() {
        #expect(ActionError.itemNotFound(id: "3001", itemType: "Part").localizedDescription == "The catalog has no Part “3001”.")
        #expect(ActionError.inventoryNotFound("Parts").errorDescription == "There’s no inventory “Parts”.")
    }
}
