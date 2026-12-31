import Foundation
import Observation

public struct RetailPrice: Codable, Sendable, Equatable {
    public let date: Date
    public let price: Double
}

struct RetailSnapshot: Codable, Sendable {
    var updated: Date?
    var listed: Set<String> = []
    var deals: [String: RetailDeal] = [:]
    var history: [String: [RetailPrice]] = [:]

    /// Falling out of the top deals is not an observed price change.
    mutating func apply(_ offers: [RetailDeal], at date: Date) -> [RetailDeal] {
        let current = Dictionary(offers.map { ($0.id, $0) }, uniquingKeysWith: { $0.price < $1.price ? $0 : $1 })
        var improved: [RetailDeal] = []
        listed = Set(current.keys)
        for (id, next) in current {
            let old = deals[id]
            if let old, next.discount > old.discount { improved.append(next) }
            deals[id] = next
            if old?.price != next.price {
                history[id, default: []].append(RetailPrice(date: date, price: next.price))
            }
        }
        updated = date
        return improved.sorted { $0.discount > $1.discount }
    }

    @concurrent static func load(_ url: URL) async throws -> Self {
        guard FileManager.default.fileExists(atPath: url.path) else { return Self() }
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
    }

    @concurrent func save(_ url: URL) async throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).write(to: url, options: .atomic)
    }
}

/// One store per market, shared by windows and background refreshes. Favorites and price
/// history are market-specific so a change of currency never counts as a discount.
@MainActor @Observable public final class RetailDealStore {
    public let country: String
    public var currency: String { BricksetDeals.currencies[country] ?? "USD" }
    public private(set) var offers: [RetailDeal] = []
    public private(set) var themes: [String] = []
    public private(set) var favorites: Set<String>
    public private(set) var error: Error?
    public private(set) var refreshing = false
    public var updated: Date? { snapshot.updated }
    private var snapshot = RetailSnapshot()
    private var favoritesKey: String { "favoriteSets." + country }
    private let url: URL
    private var flight: Task<Void, Never>?

    public init(country: String) {
        let code = BricksetDeals.currencies[country] == nil ? "US" : country
        self.country = code
        url = URL.applicationSupportDirectory.appending(path: "RetailDeals/\(code).json")
        favorites = Set(UserDefaults.standard.stringArray(forKey: "favoriteSets." + code) ?? [])
    }

    public subscript(favorite id: String) -> Bool {
        get { favorites.contains(id) }
        set {
            if newValue { favorites.insert(id) } else { favorites.remove(id) }
            UserDefaults.standard.set(Array(favorites), forKey: favoritesKey)
        }
    }

    public func deal(_ id: String) -> RetailDeal? { snapshot.deals[id] }
    public func isListed(_ id: String) -> Bool { snapshot.listed.contains(id) }
    public func history(_ id: String) -> [RetailPrice] { snapshot.history[id] ?? [] }

    private func display(_ data: RetailSnapshot) {
        snapshot = data
        offers = data.deals.values.sorted {
            $0.discount == $1.discount ? $0.id < $1.id : $0.discount > $1.discount
        }
        themes = Set(offers.map(\.theme)).subtracting([""]).sorted()
    }

    public func refresh(force: Bool = false, onImprovement: @escaping @MainActor ([RetailDeal]) async -> Void) async {
        if let flight { return await flight.value }
        let task = Task {
            defer { refreshing = false; flight = nil }
            refreshing = true
            error = nil
            do {
                if updated == nil { display(try await RetailSnapshot.load(url)) }
                if !force, let updated, updated.timeIntervalSinceNow > -3600 { return }
                let results = try await BricksetDeals.fetch(country: country)
                var next = snapshot
                let improved = next.apply(results, at: .now)
                try await next.save(url)
                display(next)
                let watched = improved.filter { favorites.contains($0.id) }
                if !watched.isEmpty { await onImprovement(watched) }
            } catch { self.error = error }
        }
        flight = task
        await task.value
    }
}
