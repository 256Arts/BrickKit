import Foundation
import Testing
@testable import BrickLinkWeb

/// Reading the monthly sales off BrickLink's price guide page, as the page's cells give them (`innerText`).
struct SalesHistoryTests {
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    private static let soldNew = """
    December\u{a0}2026

     \tQty\tEach
    1\t ~CA $773.8479
    1\t ~CA $1,250.0266

    Times Sold: \t2
    Total Qty: \t2
    Min Price: \tCA $773.8479
    Avg Price: \tCA $1,011.9373
    Qty Avg Price: \tCA $1,011.9373
    Max Price: \tCA $1,250.0266


    November 2026

     \tQty\tEach
    3\t ~CA $700.0000

    Times Sold: \t1
    Total Qty: \t3
    Min Price: \tCA $700.0000
    Avg Price: \tCA $700.0000
    Qty Avg Price: \tCA $700.0000
    Max Price: \tCA $700.0000
    """

    private static let forSale = """
    Currently Available

     \tQty\tEach
      \t1\t ~CA $814.1942

    Total Lots: \t1
    Total Qty: \t1
    Qty Avg Price: \tCA $814.1942
    """

    @Test func readsEachMonthsSummaryInUSD() throws {
        let history = try SalesHistory.parse(columns: [Self.soldNew, "(Unavailable)", Self.forSale, Self.forSale], fetched: .now,
                                             usdRate: { $0 == "CAD" ? 1.25 : nil }, calendar: Self.calendar)
        #expect(history.used.isEmpty)
        #expect(history.new.count == 2)
        let december = try #require(history.new.first)
        #expect(december.month == Self.calendar.date(from: DateComponents(year: 2026, month: 12, day: 1)))
        #expect(december.lots == 2)
        #expect(december.quantity == 2)
        #expect(abs(december.quantityAverage - 1011.9373 / 1.25) < 0.0001)
        #expect(history.new[1].quantity == 3)
    }

    @Test func mapsBrickLinkCurrencyLabels() throws {
        #expect(try SalesHistory.price("~US $0.1234") == ("USD", 0.1234))
        #expect(try SalesHistory.price("CA $1,105.09").code == "CAD")
        #expect(try SalesHistory.price("EUR 0.50").code == "EUR")
        #expect(throws: SalesHistory.ParseError.self) { try SalesHistory.price("Fr. 1.00") }
    }

    @Test func anUnknownRateFails() {
        #expect(throws: SalesHistory.ParseError.unknownCurrency("CAD")) {
            try SalesHistory.parse(columns: [Self.soldNew], fetched: .now, usdRate: { _ in nil }, calendar: Self.calendar)
        }
    }
}

struct PartOutValueTests {
    @Test func readsUSDollars() throws {
        #expect(try PartOutValue.parse(" US $1,104.35") == 1104.35)
        #expect(throws: PartOutValue.FetchError.self) { try PartOutValue.parse("CA $10.00") }
    }

    @Test func pageURL() {
        let url = PartOutValue.pageURL(setNumber: "10179-1", condition: .used)
        #expect(url.absoluteString.contains("itemNo=10179&itemSeq=1"))
        #expect(url.absoluteString.contains("itemCondition=U"))
        #expect(PartOutValue.pageURL(setNumber: "6020").absoluteString.contains("itemNo=6020&itemSeq=1"))
    }
}
