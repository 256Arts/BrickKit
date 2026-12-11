import Foundation
import Testing
@testable import BrickCore

@Suite struct SearchQueryTests {
    private func scan(_ text: String) -> [String] {
        BrickLink.SearchQuery(text).terms.map { term in
            (term.isExcluded ? "-" : "") + (term.field.map { $0 + term.relation.rawValue } ?? "") + term.value
        }
    }

    @Test func wordsPhrasesAndExclusions() {
        #expect(scan("  Plate   1 x 2 ") == ["Plate", "1", "x", "2"])
        #expect(scan("-printed tile") == ["-printed", "tile"])
        #expect(scan("\"1  x 2\" -\"with clip\"") == ["1 x 2", "-with clip"])
        #expect(scan("\"open ended") == ["open ended"])
        #expect(scan("\"\" -\"\" -- - x\"y") == ["--", "-", "x\"y"])
        #expect(scan("Ñandú") == ["Ñandú"])
    }

    @Test func fieldsAndRelations() {
        #expect(scan("year:1990 qty>5 a<=1 b>=2 c<3 d=4 e≤5 f≥6") == ["year:1990", "qty>5", "a<=1", "b>=2", "c<3", "d=4", "e<=5", "f>=6"])
        #expect(scan("color: \"light gray\" -color:red") == ["color:light gray", "-color:red"])
        #expect(scan("color: name:") == ["color:name:"])
        #expect(scan("name: ") == [])
        #expect(scan("remarks:\"\"") == ["remarks:"])
        #expect(scan("10:30 :x 3x:y") == ["10:30", ":x", "3x:y"])
    }

    @Test func domainsResolveTheirOwnFields() {
        let query = BrickLink.SearchQuery("Year>=1990 box:3 -size:big")
        let terms = query.terms { $0.lowercased() == "year" ? "year" : nil }
        #expect(terms == [
            .init(field: "year", relation: .greaterOrEqual, value: "1990"),
            .init(value: "box:3"),
            .init(value: "size:big", isExcluded: true),
        ])
        #expect(BrickLink.SearchQuery.quoted("a b") == "\"a b\"" && BrickLink.SearchQuery.quoted("") == "\"\"")
        #expect(BrickLink.SearchQuery.Relation.lessOrEqual.holds(1, 1) && !BrickLink.SearchQuery.Relation.greater.holds(1, 1))
    }

    @Test func naturalOrdering() {
        func order(_ a: String, _ b: String) -> Int {
            let x = Array(a.utf8), y = Array(b.utf8)
            return x.withUnsafeBufferPointer { px in y.withUnsafeBufferPointer { py in naturalCompare(px, py) } }
        }
        let sorted = ["3001", "2", "30010", "3001a", "10", "3002", "007", "7", "a"]
            .sorted { order($0, $1) < 0 }
        #expect(sorted == ["2", "7", "007", "10", "3001", "3001a", "3002", "30010", "a"])
        #expect(order("sw0001", "sw0010") < 0)
        #expect(order("abc", "abc") == 0)
        #expect(order("", "a") < 0)
    }

    @Test func foldingForTheIndex() {
        #expect(String(decoding: SearchText.fold("  Brick  2 x 4 "), as: UTF8.self) == "brick 2 x 4")
        #expect(String(decoding: SearchText.fold("Ñandú Crème"), as: UTF8.self) == "nandu creme")
    }
}

@MainActor @Suite struct ExchangeRateTests {
    struct Stub: ExchangeRateProvider {
        var name: String { "stub" }
        var snapshot: ExchangeRateSnapshot
        func fetch() async throws -> ExchangeRateSnapshot { snapshot }
    }

    @Test func ecbFeedParsesAgainstTheEuro() throws {
        let xml = """
        <gesmes:Envelope xmlns:gesmes="http://www.gesmes.org/xml/2002-08-01" xmlns="http://www.ecb.int/vocabulary/2002-08-01/eurofxref">
        <Cube><Cube time="2026-12-08"><Cube currency="USD" rate="2"/><Cube currency="JPY" rate="300"/>
        <Cube currency="bad" rate="1"/><Cube currency="CHF" rate="-1"/></Cube></Cube></gesmes:Envelope>
        """
        let snapshot = try ECBRateProvider.parse(Data(xml.utf8))
        #expect(snapshot.base == "EUR")
        #expect(snapshot.rates == ["USD": 2, "JPY": 300])
        #expect(throws: ExchangeRateError.self) { try ECBRateProvider.parse(Data("<Cube/>".utf8)) }
        #expect(throws: ExchangeRateError.self) { try ECBRateProvider.parse(Data("<Cube".utf8)) }
    }

    @Test func convertsThroughTheBase() {
        let store = ExchangeRateStore(snapshot: .init(base: "EUR", rates: ["USD": 2, "JPY": 300], date: .now))
        #expect(store.rate(from: "USD", to: "JPY") == 150)
        #expect(store.convert(10, from: "EUR", to: "USD") == 20)
        #expect(store.convert(300, from: "JPY", to: "EUR") == 1)
        #expect(store.rate(from: "USD", to: "GBP") == nil)
        #expect(store.currencyCodes == ["EUR", "JPY", "USD"])
    }

    @Test func refreshesAndPersists() async throws {
        let file = URL.temporaryDirectory.appending(path: "rates-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let snapshot = ExchangeRateSnapshot(base: "EUR", rates: ["USD": 2], date: .now)
        let store = ExchangeRateStore(provider: Stub(snapshot: snapshot), fileURL: file)
        #expect(store.isStale && store.rate(from: "EUR", to: "USD") == nil)
        try await store.refreshIfStale()
        #expect(!store.isStale && store.rate(from: "EUR", to: "USD") == 2)
        let reloaded = ExchangeRateStore(provider: Stub(snapshot: snapshot), fileURL: file)
        #expect(reloaded.snapshot == snapshot && !reloaded.isStale)
    }
}
