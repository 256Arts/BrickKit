import BrickWorkspace
import Foundation
import Testing

@MainActor struct BuildDistributionTests {
    private func part(_ quantity: Int) -> BrickLink.Lot {
        var lot = BrickLink.Lot(reference: .unresolved(.init(itemTypeID: "P", itemID: "3001", colorID: 5)))
        lot.quantity = quantity
        return lot
    }

    private func open(_ name: String, in folder: TemporaryFolder, wanted: Bool = false) async throws -> InventoryDocument {
        let url = folder.url.appending(path: name)
        var inventory = BrickLink.Inventory()
        inventory.purpose = .build
        inventory.lots = [part(2)]
        try inventory.bsxData(changelogID: 0).write(to: url)
        let document = InventoryDocument(id: wanted ? .brickLink(.wantedList(7)) : .library(name), fileURL: url)
        document.autosaveDelay = nil
        document.undoManager.groupsByEvent = false
        await document.load(catalog: nil)
        try #require(document.state == .ready)
        return document
    }

    @Test func multiDocumentDistributionAndUndo() async throws {
        let folder = try TemporaryFolder()
        let a = try await open("A.bsx", in: folder)
        let b = try await open("B.bsx", in: folder, wanted: true)
        let c = try await open("C.bsx", in: folder)
        let documents = [a, b, c]
        let distribution = BuildDistribution(order: [part(1), part(2)], documents: documents)
        let before = documents.map(\.revision)
        try distribution.apply()
        #expect(documents.map { $0.inventory.lots[0].have } == [2, 1, 0])
        #expect(zip(documents, before).map { $0.revision - $1 } == [1, 1, 0])
        #expect(throws: (any Error).self) { try distribution.apply() }
        try distribution.undo()
        #expect(documents.allSatisfy { $0.inventory.lots[0].have == 0 })
        #expect(throws: (any Error).self) { try distribution.undo() }
        try distribution.apply()
        a.undo()
        #expect(documents.map { $0.inventory.lots[0].have } == [0, 1, 0])
        #expect(throws: (any Error).self) { try distribution.undo() }
        #expect(b.inventory.lots[0].have == 1)
    }

    @Test func preflightChecksEveryDocumentBeforeApplyOrUndo() async throws {
        let folder = try TemporaryFolder()
        let a = try await open("A.bsx", in: folder)
        let b = try await open("B.bsx", in: folder)
        let loading = InventoryDocument(id: .library("C.bsx"), fileURL: folder.url.appending(path: "C.bsx"))
        for documents in [[a, loading], [a, a]] {
            let invalid = BuildDistribution(order: [part(4)], documents: documents)
            #expect(throws: (any Error).self) { try invalid.apply() }
        }
        let stale = BuildDistribution(order: [part(4)], documents: [a, b])
        b.modify("Other edit") { $0.lots[0].remarks = "New" }
        #expect(throws: (any Error).self) { try stale.apply() }
        #expect(!a.canUndo)
        let fresh = BuildDistribution(order: [part(4)], documents: [a, b])
        try fresh.apply()
        b.undoManager.removeAllActions()
        #expect(throws: (any Error).self) { try fresh.undo() }
        #expect(a.inventory.lots[0].have == 2)
    }
}
