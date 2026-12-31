import Foundation

/// The European Central Bank's daily reference rates (`eurofxref-daily.xml`), quoted against the euro.
public struct ECBRateProvider: ExchangeRateProvider {
    public static let feedURL = URL(string: "https://www.ecb.europa.eu/stats/eurofxref/eurofxref-daily.xml")!

    public var name: String { "ECB" }
    private let url: URL
    private let session: URLSession

    public init(url: URL = ECBRateProvider.feedURL, session: URLSession = .shared) {
        self.url = url
        self.session = session
    }

    public func fetch() async throws -> ExchangeRateSnapshot {
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw ExchangeRateError.badResponse }
        return try Self.parse(data)
    }

    /// Reads `<Cube time="…"><Cube currency="USD" rate="1.08"/>…`. Malformed or non-positive entries are skipped.
    static func parse(_ data: Data) throws -> ExchangeRateSnapshot {
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        guard parser.parse() || !reader.rates.isEmpty else { throw ExchangeRateError.badResponse }
        guard !reader.rates.isEmpty else { throw ExchangeRateError.noRates }
        return ExchangeRateSnapshot(base: "EUR", rates: reader.rates, date: reader.date ?? .now)
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var rates: [String: Double] = [:]
        var date: Date?

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            guard name == "Cube" else { return }
            if let day = attributes["time"] {
                date = try? Date(day, strategy: .iso8601.year().month().day())
            }
            guard let code = attributes["currency"], code.count == 3, code.allSatisfy({ $0.isASCII && $0.isUppercase }),
                  let text = attributes["rate"], let rate = Double(text), rate.isFinite, rate > 0 else { return }
            rates[code] = rate
        }
    }
}
