import BrickCore
import Foundation
import os

/// Fetches and caches `SalesHistory` from BrickLink's price guide page (catalogPG.asp). BrickLink has no API for
/// monthly sales; use this for history only and keep prices on a price guide API.
@MainActor
public final class SalesHistoryStore {
    public static let shared = SalesHistoryStore()

    /// Sales accrue daily; a day-old history is fresh enough.
    public static let maxAge: TimeInterval = 86_400
    private static let log = Logger(subsystem: "BrickKit", category: "SalesHistory")

    private var memory: [String: SalesHistory] = [:]
    private var fetches: [String: Task<SalesHistory, any Error>] = [:]
    private let page: BrickLinkPage
    private let directory: URL

    public init(page: BrickLinkPage = .shared,
                directory: URL = URL.cachesDirectory.appending(path: "SalesHistory", directoryHint: .isDirectory)) {
        self.page = page
        self.directory = directory
    }

    /// The history of an item and color, regardless of VAT (the page has no VAT option).
    static func cacheID(_ key: BrickLink.PriceGuide.Key) -> String {
        "\(key.itemTypeID)\(key.itemID)@\(key.colorID)"
    }

    /// The cached history, possibly outdated. Never fetches.
    public func cached(for key: BrickLink.PriceGuide.Key) -> SalesHistory? {
        let id = Self.cacheID(key)
        if let history = memory[id] { return history }
        guard let data = try? Data(contentsOf: fileURL(id)), let history = try? JSONDecoder().decode(SalesHistory.self, from: data) else { return nil }
        memory[id] = history
        return history
    }

    /// The cached history while it's under a day old, else a fresh one. Prices are converted to USD with `rates`.
    public func history(for key: BrickLink.PriceGuide.Key, rates: ExchangeRateStore) async throws -> SalesHistory {
        if let cached = cached(for: key), Date.now.timeIntervalSince(cached.fetched) < Self.maxAge { return cached }
        let id = Self.cacheID(key)
        let task = fetches[id] ?? Task { try await fetch(key, rates: rates) }
        fetches[id] = task
        defer { fetches[id] = nil }
        let history = try await task.value
        memory[id] = history
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(history).write(to: fileURL(id), options: .atomic)
        return history
    }

    private func fileURL(_ id: String) -> URL {
        directory.appending(path: id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? id).appendingPathExtension("json")
    }

    public static func pageURL(for key: BrickLink.PriceGuide.Key) -> URL {
        var components = URLComponents(string: "https://www.bricklink.com/catalogPG.asp")!
        components.queryItems = [URLQueryItem(name: String(key.itemTypeID), value: key.itemID)]
        if key.colorID != 0 { components.queryItems?.append(URLQueryItem(name: "colorID", value: String(key.colorID))) }
        // Four decimals: a part's monthly average is often a fraction of a cent.
        components.queryItems?.append(URLQueryItem(name: "prDec", value: "4"))
        return components.url!
    }

    /// The `innerText` of each cell of the sales row; `[]` once the page shows no sales; `null` until it renders.
    static let script = """
    const row = document.querySelector('tr[valign="TOP"][bgcolor="#EEEEEE"]');
    if (row) return Array.from(row.children).map(cell => cell.innerText);
    const text = document.body ? document.body.innerText : "";
    return text.includes("Last 6 Months Sales") || text.includes("No Item(s) were found") ? [] : null;
    """

    private func fetch(_ key: BrickLink.PriceGuide.Key, rates: ExchangeRateStore) async throws -> SalesHistory {
        if let columns = try await page.evaluate(Self.pageURL(for: key), script: Self.script) as? [String] {
            return try SalesHistory.parse(columns: columns, fetched: .now) { rates.rate(from: "USD", to: $0) }
        }
        Self.log.error("No sales on BrickLink's price guide page for \(key.description)")
        return SalesHistory(fetched: .now)
    }
}
