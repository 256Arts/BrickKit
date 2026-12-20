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
            return try BrickOwlCollection.decode(Data("[]".utf8))
        }
        try connection.checkConnection()
        #expect(connection.isConnected)
        let collection = try await connection.refresh()
        #expect(collection.count == 0)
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
            return try BrickOwlCollection.decode(Data("[]".utf8))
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
        let connection = BrickOwlConnection(credentials: credentials) { _ in
            try BrickOwlCollection.decode(Data(#"[{"boid":"123456-81","qty":"5","con":"new"}]"#.utf8))
        }
        let collection = try await connection.refresh(connectingWith: "test")
        #expect(credentials.credential() == "test")
        let preview = try await collection.preview(catalog: await workspace.loadedCatalog())
        let copy = try preview.localCopy(selected: Set(preview.lots.map(\.id)), currencyCode: "CAD")
        let id = try await workspace.saveToLibrary(copy, named: "Collection")
        let document = try await workspace.actions.document(id)
        document.undoManager.groupsByEvent = false
        let lot = try #require(document.inventory.lots.first)
        _ = try document.apply(.moveToLocation(lots: [lot.id], to: "Shelf A", quantity: 2))
        let revision = document.revision
        // Reopen to perform another download without waiting for the request throttle.
        let reopened = BrickOwlConnection(credentials: credentials) { _ in
            try BrickOwlCollection.decode(Data("[]".utf8))
        }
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
