import Foundation
import Observation

/// Currency exchange rates relative to the US dollar, from the European Central Bank and FloatRates
/// (`Currency`). The last successful download is cached on disk, so rates work offline.
@MainActor @Observable
public final class ExchangeRates {
    public enum Provider: String, CaseIterable, Codable, Sendable {
        case ecb
        case floatRates

        public var name: String {
            switch self {
            case .ecb: "European Central Bank"
            case .floatRates: "FloatRates"
            }
        }

        public var homepage: URL {
            switch self {
            case .ecb: URL(string: "https://www.ecb.europa.eu/")!
            case .floatRates: URL(string: "https://www.floatrates.com/")!
            }
        }

        var feed: URL {
            switch self {
            case .ecb: URL(string: "https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml")!
            case .floatRates: URL(string: "https://www.floatrates.com/daily/usd.xml")!
            }
        }
    }

    public enum UpdateError: LocalizedError, Sendable {
        /// A feed answered, but not with rates we could use.
        case unusableFeed(String)
        /// No feed could be used; one reason per provider.
        case noFeedAvailable([String])

        public var errorDescription: String? {
            switch self {
            case let .unusableFeed(detail):
                String(localized: "The exchange rate feed couldn’t be used (\(detail)).")
            case let .noFeedAvailable(details):
                String(localized: "Exchange rates couldn’t be updated. \(details.joined(separator: " "))")
            }
        }
    }

    /// Units of each currency per US dollar, by provider. Where both publish a currency, the ECB's official
    /// reference rate is used (`Provider.preference`) and FloatRates covers the rest. No currency is excluded.
    public internal(set) var rates: [Provider: [String: Double]] = [:]
    public private(set) var lastUpdate: Date?

    @ObservationIgnored private let fileURL: URL?
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private var updateTask: Task<Void, any Error>?

    public static var defaultFileURL: URL {
        URL.cachesDirectory.appending(path: "BrickKit/ExchangeRates.plist")
    }

    /// - Parameter fileURL: Where rates are cached; `nil` keeps them in memory only.
    public init(fileURL: URL? = ExchangeRates.defaultFileURL, session: URLSession = .shared) {
        self.fileURL = fileURL
        self.session = session
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let stored = try? PropertyListDecoder().decode(Stored.self, from: data) {
            rates = stored.rates
            lastUpdate = stored.lastUpdate
        }
    }

    /// Units of `currencyCode` per US dollar; `nil` if unknown.
    public func rate(for currencyCode: String) -> Double? {
        if currencyCode == "USD" { return 1 }
        return provider(for: currencyCode).flatMap { rates[$0]?[currencyCode] }
    }

    /// The factor converting `from` amounts into `to` amounts.
    public func crossRate(from: String, to: String) -> Double? {
        guard let f = rate(for: from), let t = rate(for: to) else { return nil }
        return from == to ? 1 : t / f
    }

    /// Every currency with a rate, sorted (always includes USD).
    public var currencyCodes: [String] {
        Set(rates.values.flatMap(\.keys)).union(["USD"]).sorted()
    }

    /// The provider whose rate `rate(for:)` uses.
    public func provider(for currencyCode: String) -> Provider? {
        Provider.preference.first { rates[$0]?[currencyCode] != nil }
    }

    /// Downloads unless the rates are younger than `maxAge`.
    public func updateIfNeeded(maxAge: TimeInterval = 86_400) async throws {
        if let lastUpdate, -lastUpdate.timeIntervalSinceNow < maxAge { return }
        try await update()
    }

    /// Downloads all feeds. One failing feed keeps its cached rates; throws only if all fail.
    public func update() async throws {
        if let updateTask { return try await updateTask.value }
        let task = Task { try await performUpdate() }
        updateTask = task
        defer { updateTask = nil }
        try await task.value
    }

    private func performUpdate() async throws {
        let session = session
        var fetched: [Provider: [String: Double]] = [:]
        var failures: [String] = []
        await withTaskGroup(of: (Provider, Result<[String: Double], any Error>).self) { group in
            for provider in Provider.allCases {
                group.addTask {
                    do {
                        let (data, response) = try await session.data(from: provider.feed)
                        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                            throw UpdateError.unusableFeed("HTTP \(http.statusCode)")
                        }
                        return (provider, .success(try Self.parse(data, provider: provider)))
                    } catch {
                        return (provider, .failure(error))
                    }
                }
            }
            for await (provider, result) in group {
                switch result {
                case let .success(rates): fetched[provider] = rates
                case let .failure(error): failures.append("\(provider.name): \(error.localizedDescription)")
                }
            }
        }
        guard !fetched.isEmpty else { throw UpdateError.noFeedAvailable(failures) }
        rates = Self.merge(cached: rates, fetched: fetched)
        lastUpdate = .now
        save()
    }

    /// Each provider's newest rates: freshly fetched feeds replace their cached copy, the others stay cached.
    /// Both providers' rates are kept whole; `Provider.preference` picks between them per currency on lookup.
    nonisolated static func merge(cached: [Provider: [String: Double]], fetched: [Provider: [String: Double]]) -> [Provider: [String: Double]] {
        cached.merging(fetched) { _, fresh in fresh }
    }

    func save() {
        guard let fileURL else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? PropertyListEncoder().encode(Stored(rates: rates, lastUpdate: lastUpdate)) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    private struct Stored: Codable {
        var rates: [Provider: [String: Double]]
        var lastUpdate: Date?
    }

    // MARK: Feeds

    /// Reads one provider's feed into units of each currency per US dollar (USD itself included as 1).
    nonisolated static func parse(_ data: Data, provider: Provider) throws -> [String: Double] {
        let reader = RateFeedReader(provider: provider)
        let parser = XMLParser(data: data)
        parser.delegate = reader
        guard parser.parse() else {
            let detail = parser.parserError?.localizedDescription ?? String(localized: "malformed XML")
            throw UpdateError.unusableFeed(detail)
        }
        let quotes = reader.quotes
        switch provider {
        case .ecb:
            // Quoted per euro; rebase onto the dollar.
            guard let eurToUSD = quotes["USD"] else {
                throw UpdateError.unusableFeed(String(localized: "the ECB feed has no US dollar rate"))
            }
            var perDollar = quotes.mapValues { $0 / eurToUSD }
            perDollar["EUR"] = 1 / eurToUSD
            return perDollar
        case .floatRates:
            guard !quotes.isEmpty else {
                throw UpdateError.unusableFeed(String(localized: "the FloatRates feed lists no currencies"))
            }
            var perDollar = quotes
            perDollar["USD"] = 1
            return perDollar
        }
    }
}

extension ExchangeRates.Provider {
    /// Whose rate wins for a currency both publish: earlier first. Official reference rates beat aggregated ones.
    static let preference: [Self] = [.ecb, .floatRates]
}

/// Collects `code → rate` pairs from either feed. ECB: `<Cube currency="USD" rate="1.08"/>` (per euro).
/// FloatRates: `<item>` with `<targetCurrency>` and `<exchangeRate>` children (per dollar).
private final class RateFeedReader: NSObject, XMLParserDelegate {
    let provider: ExchangeRates.Provider
    private(set) var quotes: [String: Double] = [:]
    private var item: [String: String]?
    private var characters = ""

    init(provider: ExchangeRates.Provider) {
        self.provider = provider
    }

    private func record(code: String?, rate: String?) {
        guard let code = code?.trimmingCharacters(in: .whitespacesAndNewlines),
              code.count == 3, code.allSatisfy({ $0.isASCII && $0.isUppercase }),
              let value = rate.flatMap({ Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }),
              value.isFinite, value > 0 else { return }
        quotes[code] = value
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes: [String: String] = [:]) {
        characters = ""
        switch provider {
        case .ecb:
            if elementName == "Cube" { record(code: attributes["currency"], rate: attributes["rate"]) }
        case .floatRates:
            if elementName == "item" { item = [:] }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        characters += string
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        guard provider == .floatRates, item != nil else { return }
        if elementName == "item" {
            record(code: item?["targetCurrency"], rate: item?["exchangeRate"])
            item = nil
        } else {
            item?[elementName] = characters
        }
    }
}
