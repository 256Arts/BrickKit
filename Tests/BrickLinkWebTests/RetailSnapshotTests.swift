import Foundation
import Testing
@testable import BrickLinkWeb

@Test func observedDiscountChanges() throws {
    let link = try #require(URL(string: "https://example.com"))
    func offer(_ price: Double) -> RetailDeal {
        RetailDeal(id: "123-1", name: "Set", theme: "Test", price: price, retail: 100, url: link)
    }
    var snapshot = RetailSnapshot()
    #expect(snapshot.apply([offer(80)], at: .now).isEmpty)
    #expect(snapshot.apply([], at: .now).isEmpty)
    #expect(snapshot.listed.isEmpty)
    #expect(snapshot.apply([offer(80)], at: .now).isEmpty)
    #expect(snapshot.apply([offer(75), offer(60)], at: .now) == [offer(60)])
    #expect(snapshot.apply([offer(70)], at: .now).isEmpty)
    let saved = try JSONDecoder().decode(RetailSnapshot.self, from: JSONEncoder().encode(snapshot))
    #expect(saved.history["123-1"]?.map(\.price) == [80, 60, 70])
    #expect(saved.listed == ["123-1"])
}

@Test func partOutScore() {
    #expect(PartOutValue.rating(value: 200, price: 100, releaseYear: nil) == 0.8)
    #expect(PartOutValue.rating(value: 300, price: 100, releaseYear: 1990) == 1.04)
    #expect(PartOutValue.rating(value: 200, price: 0, releaseYear: nil) == nil)
}
