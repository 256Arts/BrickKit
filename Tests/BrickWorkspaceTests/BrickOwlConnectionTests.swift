import Foundation
import Testing
@testable import BrickOwl
@testable import BrickWorkspace

@Suite @MainActor struct BrickOwlConnectionTests {
    @Test func failedConnectionDoesNotPersistKey() async throws {
        let credentials = BrickLink.InMemoryCredentialStore()
        let connection = BrickOwlConnection(credentials: credentials) { _ in throw BrickOwlClient.Failure.accessDenied }
        await #expect(throws: BrickOwlClient.Failure.accessDenied) { try await connection.refresh(connectingWith: "test") }
        #expect(credentials.credential() == nil)
        #expect(!connection.isConnected)
        #expect(!connection.isRefreshing)
    }

    @Test func refreshUsesStoredKeyAndDisconnectInvalidatesSession() async throws {
        let credentials = BrickLink.InMemoryCredentialStore(credential: "test")
        let connection = BrickOwlConnection(credentials: credentials) { key in
            #expect(key == "test")
            return []
        }
        try connection.checkConnection()
        #expect(connection.isConnected)
        _ = try await connection.refresh()
        let revision = connection.revision
        try connection.disconnect()
        #expect(connection.revision != revision)
        #expect(!connection.isConnected)
        #expect(credentials.credential() == nil)
    }

    @Test func disconnectDuringConnectCannotResurrectKey() async throws {
        let credentials = BrickLink.InMemoryCredentialStore()
        let (started, start) = AsyncStream<Void>.makeStream()
        let (finish, end) = AsyncStream<Void>.makeStream()
        let connection = BrickOwlConnection(credentials: credentials) { _ in
            start.finish()
            for await _ in finish {}
            return []
        }
        let request = Task { try await connection.refresh(connectingWith: "test") }
        for await _ in started {}
        try connection.disconnect()
        end.finish()
        await #expect(throws: CancellationError.self) { try await request.value }
        #expect(!connection.isConnected)
        #expect(credentials.credential() == nil)
    }

    @Test func refreshingAndDisconnectingLeaveLocalLocationsAlone() async throws {
        let folder = try TemporaryFolder()
        let workspace = try makeActionsWorkspace(folder)
        let credentials = BrickLink.InMemoryCredentialStore()
        // Inject model columns, not a guessed API response. Reopen the connection for the second download.
        let connection = BrickOwlConnection(credentials: credentials) { _ in
            [BrickOwlTable(name: "", rows: [["A": "771344-81", "B": "5"]])]
        }
        let tables = try await connection.refresh(connectingWith: "test")
        var mapping = BrickOwlTable.Mapping()
        mapping.boid = "A"
        mapping.quantity = "B"
        let preview = try await tables[0].preview(mapping, catalog: await workspace.loadedCatalog())
        let copy = try preview.localCopy(selected: Set(preview.lots.map(\.id)), currencyCode: "CAD")
        let id = try await workspace.saveToLibrary(copy, named: "Collection")
        let document = try await workspace.actions.document(id)
        document.undoManager.groupsByEvent = false
        let lot = try #require(document.inventory.lots.first)
        _ = try document.apply(.moveToLocation(lots: [lot.id], to: "Shelf A", quantity: 2))
        let revision = document.revision
        let reopened = BrickOwlConnection(credentials: credentials) { _ in [] }
        try reopened.checkConnection()
        #expect(reopened.isConnected)
        _ = try await reopened.refresh()
        try reopened.disconnect()
        #expect(credentials.credential() == nil)
        #expect(document.revision == revision)
        #expect(document.inventory.lots.map(\.collectionLocation) == ["", "Shelf A"])
        #expect(document.inventory.lots.map(\.quantity) == [3, 2])
    }
}
