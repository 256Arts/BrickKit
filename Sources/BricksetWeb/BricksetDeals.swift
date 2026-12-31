import Foundation
import SwiftSoup

public struct RetailDeal: Codable, Sendable, Hashable, Identifiable {
    /// Brickset set number, including the variant (e.g. 43273-1).
    public let id: String
    public let name: String
    public let theme: String
    public let price: Double
    public let retail: Double
    public let url: URL
    public let year: Int?

    public var discount: Double { retail > 0 ? 1 - price / retail : 0 }

    public init(id: String, name: String, theme: String, price: Double, retail: Double, url: URL, year: Int? = nil) {
        self.id = id
        self.name = name
        self.theme = theme
        self.price = price
        self.retail = retail
        self.url = url
        self.year = year
    }
}

public enum BricksetDeals {
    /// Amazon storefronts listed by Brickset, keyed by ISO country code.
    public static let currencies = [
        "AU": "AUD", "CA": "CAD", "DE": "EUR", "ES": "EUR", "FR": "EUR", "GB": "GBP",
        "IT": "EUR", "NL": "EUR", "PL": "PLN", "SE": "SEK", "US": "USD",
    ]

    /// Top two pages by discount. A failed or unrecognizable page throws rather than replacing cached deals.
    public static func fetch(country: String) async throws -> [RetailDeal] {
        try await fetch(country: country) { url in
            let (data, response) = try await URLSession.shared.data(from: url)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                  let html = String(data: data, encoding: .utf8) else { throw URLError(.badServerResponse) }
            return html
        }
    }

    static func fetch(country: String, load: (URL) async throws -> String) async throws -> [RetailDeal] {
        guard currencies[country] != nil,
              let url = URL(string: "https://brickset.com/buy/country-\(country)/vendor-amazon/order-percentdiscount")
        else { throw URLError(.unsupportedURL) }
        let first = try await parse(load(url))
        var deals = first.deals
        if first.hasSecondPage {
            deals += try await parse(load(url.appending(path: "page-2"))).deals
        }
        try Task.checkCancellation()
        var seen = Set<String>()
        return deals.filter { seen.insert($0.id).inserted }
    }

    static func parse(_ html: String) throws -> (deals: [RetailDeal], hasSecondPage: Bool) {
        let document = try SwiftSoup.parse(html)
        var deals: [RetailDeal] = []
        for label in try document.select("td.disc") {
            guard let row = label.parent(),
                  let title = try row.select("h3 a").first(), !title.ownText().isEmpty,
                  let tags = try row.select("h3 + .tags").first() else { continue }
            let links = try tags.select("a").array()
            guard links.count >= 2, !links[0].ownText().isEmpty, !links[1].ownText().isEmpty,
                  let offer = try row.select(".price a").first(),
                  let original = try row.select(".originalprice a").first(),
                  let url = URL(string: try offer.attr("href")), url.scheme == "https", url.host() != nil,
                  let price = amount(offer.ownText()), let retail = amount(original.ownText()),
                  price > 0, price < retail, retail.isFinite, 1 - price / retail <= 0.8 else { continue }
            let year = try tags.select(".year").first().flatMap { Int($0.ownText()) }
            deals.append(RetailDeal(id: links[0].ownText(), name: title.ownText(), theme: links[1].ownText(),
                                    price: price, retail: retail, url: url, year: year))
        }
        guard !deals.isEmpty else { throw URLError(.cannotParseResponse) }
        return (deals, try !document.select("a[href$=/page-2]").isEmpty())
    }

    /// Brickset mixes grouping and decimal separators. Only a final group of one or two digits is fractional.
    private static func amount(_ text: String) -> Double? {
        let number = text.filter { $0.isNumber || $0 == "." || $0 == "," }
        if let separator = number.lastIndex(where: { $0 == "." || $0 == "," }) {
            let fraction = number[number.index(after: separator)...]
            if (1...2).contains(fraction.count) {
                return Double(number[..<separator].filter(\.isNumber) + "." + fraction)
            }
        }
        return Double(number.filter(\.isNumber))
    }
}
