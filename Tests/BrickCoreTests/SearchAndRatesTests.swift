import Foundation
import Testing
@testable import BrickCore

@Suite struct SearchTermScannerTests {
    private func scan(_ text: String) -> [String] {
        BrickLink.CatalogIndex.parseTerms(text).map { ($0.negated ? "-" : "") + String(decoding: $0.text, as: UTF8.self) }
    }

    @Test func wordsPhrasesAndNegation() {
        #expect(scan("  Plate   1 x 2 ") == ["plate", "1", "x", "2"])
        #expect(scan("-printed tile") == ["-printed", "tile"])
        #expect(scan("\"1  x 2\" -\"with clip\"") == ["1 x 2", "-with clip"])
        #expect(scan("\"open ended") == ["open ended"])
        #expect(scan("\"\" -\"\" -- ") == ["--"])
        #expect(scan("x - \"") == ["x", "-", "\""])
        #expect(scan("Ñandú") == ["nandu"])
    }

    @Test func numbersForPartColorCodes() {
        #expect(BrickLink.SearchTerm(text: Array("4211388".utf8)).number == 4_211_388)
        #expect(BrickLink.SearchTerm(text: Array("0".utf8)).number == nil)
        #expect(BrickLink.SearchTerm(text: Array("12a".utf8)).number == nil)
        #expect(BrickLink.SearchTerm(text: Array("42".utf8), negated: true).number == nil)
    }

    @Test func naturalOrdering() {
        func order(_ a: String, _ b: String) -> Int {
            let x = Array(a.utf8) + [0], y = Array(b.utf8) + [0]
            return x.withUnsafeBufferPointer { px in
                y.withUnsafeBufferPointer { py in naturalCompare((px.baseAddress!, x.count - 1), (py.baseAddress!, y.count - 1)) }
            }
        }
        let sorted = ["3001", "2", "30010", "3001a", "10", "3002", "007", "7", "a"]
            .sorted { order($0, $1) < 0 }
        #expect(sorted == ["2", "7", "007", "10", "3001", "3001a", "3002", "30010", "a"])
        #expect(order("sw0001", "sw0010") < 0)
        #expect(order("abc", "abc") == 0)
        #expect(order("", "a") < 0)
    }
}

@MainActor @Suite struct ExchangeRateFeedTests {
    @Test func ecbIsRebasedOnTheDollar() throws {
        let xml = """
        <gesmes:Envelope xmlns:gesmes="http://www.gesmes.org/xml/2002-08-01" xmlns="http://www.ecb.int/vocabulary/2002-08-01/eurofxref">
        <Cube><Cube time="2026-12-08"><Cube currency="USD" rate="2"/><Cube currency="JPY" rate="300"/>
        <Cube currency="bad" rate="1"/><Cube currency="CHF" rate="-1"/></Cube></Cube></gesmes:Envelope>
        """
        let rates = try ExchangeRates.parse(Data(xml.utf8), provider: .ecb)
        #expect(rates == ["USD": 1, "JPY": 150, "EUR": 0.5])
        #expect(throws: ExchangeRates.UpdateError.self) { try ExchangeRates.parse(Data("<Cube/>".utf8), provider: .ecb) }
        #expect(throws: ExchangeRates.UpdateError.self) { try ExchangeRates.parse(Data("<Cube".utf8), provider: .ecb) }
    }

    @Test func floatRatesAddsTheDollar() throws {
        let xml = """
        <channel><item><baseCurrency>USD</baseCurrency><targetCurrency>AUD</targetCurrency><exchangeRate>1.5</exchangeRate></item>
        <item><targetCurrency> NZD </targetCurrency><exchangeRate> 1.7 </exchangeRate></item></channel>
        """
        #expect(try ExchangeRates.parse(Data(xml.utf8), provider: .floatRates) == ["AUD": 1.5, "NZD": 1.7, "USD": 1])
        #expect(throws: ExchangeRates.UpdateError.self) {
            try ExchangeRates.parse(Data("<channel/>".utf8), provider: .floatRates)
        }
    }

    @Test func ecbWinsSharedCurrencies() {
        let cached: [ExchangeRates.Provider: [String: Double]] = [.ecb: ["EUR": 0.8, "USD": 1, "RUB": 90], .floatRates: ["GBP": 0.7]]
        let fetched: [ExchangeRates.Provider: [String: Double]] = [.floatRates: ["EUR": 0.9, "CAD": 1.4, "USD": 1]]
        let merged = ExchangeRates.merge(cached: cached, fetched: fetched)
        #expect(merged == [.ecb: ["EUR": 0.8, "USD": 1, "RUB": 90], .floatRates: ["EUR": 0.9, "CAD": 1.4, "USD": 1]])

        let rates = ExchangeRates(fileURL: nil)
        rates.rates = merged
        #expect(rates.rate(for: "EUR") == 0.8 && rates.provider(for: "EUR") == .ecb)
        #expect(rates.rate(for: "CAD") == 1.4 && rates.provider(for: "CAD") == .floatRates)
        #expect(rates.rate(for: "RUB") == 90)
        #expect(rates.rate(for: "GBP") == nil)
        #expect(rates.crossRate(from: "EUR", to: "CAD") == 1.4 / 0.8)
        #expect(rates.currencyCodes == ["CAD", "EUR", "RUB", "USD"])
    }
}
