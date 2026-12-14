import Foundation
import Testing
@testable import BrickWorkspace

@Suite struct AccountModelsTests {
    typealias Day = BrickLink.Day

    @Test func dayArithmeticCrossesMonthsAndYears() {
        #expect(Day(year: 2024, month: 2, day: 28).adding(days: 1) == Day(year: 2024, month: 2, day: 29))
        #expect(Day(year: 2023, month: 2, day: 28).adding(days: 1) == Day(year: 2023, month: 3, day: 1))
        #expect(Day(year: 2026, month: 12, day: 31).adding(days: 1) == Day(year: 2027, month: 1, day: 1))
        #expect(Day(year: 2027, month: 1, day: 1).adding(days: -366) == Day(year: 2025, month: 12, day: 31))
        #expect(Day(year: 2026, month: 3, day: 7).description == "2026-03-07")
    }

    @Test func dayOrderingAndDates() throws {
        let days = [Day(year: 2026, month: 1, day: 2), Day(year: 2025, month: 12, day: 31), Day(year: 2026, month: 1, day: 1)]
        #expect(days.sorted().map(\.description) == ["2025-12-31", "2026-01-01", "2026-01-02"])

        let tokyo = try #require(TimeZone(identifier: "Asia/Tokyo"))
        let day = Day(year: 2026, month: 3, day: 8) // DST starts in Toronto
        let start = day.date(in: tokyo)
        #expect(Day(start, in: tokyo) == day && Day(start.addingTimeInterval(-1), in: tokyo) == day.adding(days: -1))
        let toronto = try #require(TimeZone(identifier: "America/Toronto"))
        #expect(Day(day.date(in: toronto), in: toronto) == day)
        #expect(Day("2026-03-08T12:00:00Z") == day && Day("2026-13-01") == nil && Day("soon") == nil)
    }

    @Test func statusParsing() {
        #expect(BrickLink.Order.Status(brickLink: "PAID") == .paid)
        #expect(BrickLink.Order.Status(brickLink: "npb") == .npb)
        #expect(BrickLink.Order.Status(brickLink: "Cancelled") == .cancelled)
        #expect(BrickLink.Order.Status(brickLink: "PURGED") == .unknown)
        #expect(BrickLink.Order.Status.ocr.rawValue == "OCR" && BrickLink.Order.Status.pending.rawValue == "Pending")
        #expect(BrickLink.Order.Status.nss.localizedName == "Non-Shipping Seller (NSS)")
    }

    @Test func orderRoundTrips() throws {
        var order = BrickLink.Order(id: "12345", kind: .received, date: Day(year: 2026, month: 12, day: 1))
        order.otherParty = "buyer"; order.status = .paid; order.lastUpdated = Day(year: 2026, month: 12, day: 2)
        order.grandTotal = 12.5; order.additionalCharge2 = 1; order.paymentCurrencyCode = "CAD"; order.countryCode = "CA"
        order.paymentDate = Day(year: 2026, month: 12, day: 2); order.address = "1 Main St"; order.payload = Data([1, 2, 3])
        #expect(order.title == "Order #12345 (buyer)")

        for data in [try JSONEncoder().encode(order), try PropertyListEncoder().encode(order)] {
            let decoded = try (data.first == UInt8(ascii: "{") ? JSONDecoder().decode(BrickLink.Order.self, from: data)
                : PropertyListDecoder().decode(BrickLink.Order.self, from: data))
            #expect(decoded == order)
        }
        let json = String(decoding: try JSONEncoder().encode(order), as: UTF8.self)
        #expect(json.contains("\"2026-12-01\"") && json.contains("\"Paid\""))
        let unknown = Data(json.replacingOccurrences(of: "\"Paid\"", with: "\"Purged\"").utf8)
        #expect(try JSONDecoder().decode(BrickLink.Order.self, from: unknown).status == .unknown)
    }

    @Test func titles() {
        var cart = BrickLink.Cart(sellerID: 7); cart.storeName = "Bricks"
        #expect(cart.id == 7 && cart.title == "Cart in Bricks")
        var list = BrickLink.WantedList(id: 42)
        #expect(list.title == "Wanted List 42")
        list.name = "Castle"
        #expect(list.title == "Wanted List Castle")
    }
}
