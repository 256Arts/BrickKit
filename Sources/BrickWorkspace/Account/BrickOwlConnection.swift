import BrickOwl
import Foundation
import Observation

/// One connection across windows, separate from the BrickLink account. Only an open sheet
/// owns downloaded rows; the connection doesn't cache the response or the key in memory.
@MainActor @Observable
public final class BrickOwlConnection {
    public private(set) var isConnected = false
    public private(set) var isRefreshing = false
    public private(set) var revision = UUID()
    private let credentials: any BrickLink.CredentialStore
    private let download: @Sendable (String) async throws -> BrickOwlCollection
    private var nextRequest = ContinuousClock.now

    init(credentials: any BrickLink.CredentialStore = BrickLink.KeychainCredentialStore(
        service: "Brick Owl", account: "collection", synchronizes: false
    ), download: @escaping @Sendable (String) async throws -> BrickOwlCollection = BrickOwlClient.collection(key:)) {
        self.credentials = credentials
        self.download = download
    }

    public func checkConnection() throws {
        isConnected = try credentials.credential() != nil
    }

    /// A new key isn't committed until a supported response comes back. There is no polling.
    public func refresh(connectingWith offered: String? = nil) async throws -> BrickOwlCollection {
        guard !isRefreshing, ContinuousClock.now >= nextRequest else { throw BrickOwlClient.Failure.throttled }
        guard !isConnected || offered == nil else { throw BrickOwlClient.Failure.accessDenied }
        guard let key = try offered ?? credentials.credential(), !key.isEmpty else {
            throw BrickOwlClient.Failure.accessDenied
        }
        isRefreshing = true
        defer { isRefreshing = false }
        nextRequest = ContinuousClock.now + .seconds(1)
        let start = revision
        let collection = try await download(key)
        try Task.checkCancellation()
        guard start == revision else { throw CancellationError() }
        if offered != nil { try credentials.setCredential(key) }
        isConnected = true
        return collection
    }

    public func disconnect() throws {
        revision = UUID()
        try credentials.setCredential(nil)
        isConnected = false
    }
}
