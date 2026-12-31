import Foundation
import Observation
import os

/// Holds the latest exchange rates from one provider, persists them as JSON, refreshes them when stale, and converts
/// between any two currencies it knows (through the provider's base currency).
@MainActor @Observable
public final class ExchangeRateStore {
    public static var defaultFileURL: URL {
        URL.cachesDirectory.appending(path: "BrickKit/ExchangeRates.json")
    }

    /// Rates older than this are refreshed by `refreshIfStale()`.
    public static let maxAge: TimeInterval = 86_400

    public private(set) var snapshot: ExchangeRateSnapshot?
    /// When rates were last fetched successfully (not the publication date).
    public private(set) var lastRefresh: Date?

    @ObservationIgnored private let provider: any ExchangeRateProvider
    @ObservationIgnored private let fileURL: URL?
    @ObservationIgnored private var refresh: Task<Void, any Error>?
    @ObservationIgnored private static let log = Logger(subsystem: "BrickKit", category: "ExchangeRates")

    private struct Stored: Codable {
        var snapshot: ExchangeRateSnapshot
        var fetched: Date
    }

    public init(provider: any ExchangeRateProvider = ECBRateProvider(), fileURL: URL? = ExchangeRateStore.defaultFileURL) {
        self.provider = provider
        self.fileURL = fileURL
        if let fileURL, let data = try? Data(contentsOf: fileURL), let stored = try? JSONDecoder().decode(Stored.self, from: data) {
            snapshot = stored.snapshot
            lastRefresh = stored.fetched
        }
    }

    /// Every code with a rate, sorted, including the base.
    public var currencyCodes: [String] {
        guard let snapshot else { return [] }
        return Set(snapshot.rates.keys).union([snapshot.base]).sorted()
    }

    /// How many units of `to` one unit of `from` buys, or nil when either is unknown.
    public func rate(from: String, to: String) -> Double? {
        guard let perBase = unitsPerBase(from), let target = unitsPerBase(to) else { return nil }
        return target / perBase
    }

    /// `amount` of `from` expressed in `to`, or nil when either is unknown.
    public func convert(_ amount: Double, from: String, to: String) -> Double? {
        rate(from: from, to: to).map { amount * $0 }
    }

    private func unitsPerBase(_ code: String) -> Double? {
        guard let snapshot else { return nil }
        if code == snapshot.base { return 1 }
        guard let rate = snapshot.rates[code], rate > 0 else { return nil }
        return rate
    }

    public var isStale: Bool {
        guard let lastRefresh else { return true }
        return Date.now.timeIntervalSince(lastRefresh) >= Self.maxAge
    }

    /// Fetches only when there are no rates or they're stale. Concurrent callers share one fetch.
    public func refreshIfStale() async throws {
        if isStale { try await refreshNow() }
    }

    public func refreshNow() async throws {
        if let refresh { return try await refresh.value }
        let provider = provider
        let task = Task { [weak self] in
            let fetched = try await provider.fetch()
            self?.adopt(fetched)
        }
        refresh = task
        defer { refresh = nil }
        try await task.value
    }

    private func adopt(_ fetched: ExchangeRateSnapshot) {
        snapshot = fetched
        lastRefresh = .now
        guard let fileURL, let data = try? JSONEncoder().encode(Stored(snapshot: fetched, fetched: .now)) else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: fileURL, options: .atomic)
        } catch {
            Self.log.error("Couldn't save exchange rates: \(error.localizedDescription)")
        }
    }

    /// A store holding fixed rates, for tests and previews.
    public init(snapshot: ExchangeRateSnapshot) {
        provider = ECBRateProvider()
        fileURL = nil
        self.snapshot = snapshot
        lastRefresh = .now
    }
}
