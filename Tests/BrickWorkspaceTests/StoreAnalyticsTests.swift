import Foundation
import Testing
@testable import BrickWorkspace

@Suite struct StoreAnalyticsTests {
    typealias Report = BrickLink.StoreAnalytics
    let today = BrickLink.Day(year: 2024, month: 3, day: 2)

    private func sale(_ id: String, daysAgo: Int = 0, buyer: String = "", subtotal: Double = 10,
                      currency: String = "USD") -> BrickLink.Order {
        var order = BrickLink.Order(id: id, kind: .received, date: today.adding(days: -daysAgo))
        order.status = .paid
        order.otherParty = buyer
        order.subtotal = subtotal
        order.grandTotal = subtotal + 7
        order.currencyCode = currency
        order.itemCount = 10
        order.lotCount = 2
        return order
    }

    @Test func countsOnlySalesByStatusAndDirection() {
        var orders = BrickLink.Order.Status.allCases.map { status in
            var order = sale(status.rawValue)
            order.status = status
            return order
        }
        var purchase = sale("purchase")
        purchase.kind = .placed
        orders.append(purchase)
        let report = Report(orders: orders, period: .month, ending: today)
        #expect(report.orderCount == 5) // paid, packed, shipped, received, completed
        #expect(report.buyerCount == 0 && report.repeatBuyerCount == 0)
        #expect(report.lotCount == 10 && report.itemCount == 50)
        #expect(report.sales.first?.subtotal == 50)
    }

    @Test func calendarDaysIncludeBothEndsAndFillGaps() throws {
        let orders = [sale("old", daysAgo: 7), sale("start", daysAgo: 6), sale("leap", daysAgo: 2),
                      sale("today"), sale("today2", subtotal: 12), sale("future", daysAgo: -1)]
        let report = Report(orders: orders, period: .week, ending: today)
        let sales = try #require(report.sales.first)
        #expect(sales.days.map(\.id.description) == ["2024-02-25", "2024-02-26", "2024-02-27", "2024-02-28",
                                                  "2024-02-29", "2024-03-01", "2024-03-02"])
        #expect(sales.days.map(\.orderCount) == [1, 0, 0, 0, 1, 0, 2])
        #expect(sales.days.map(\.subtotal) == [10, 0, 0, 0, 10, 0, 22])
        #expect(sales.subtotal == 42 && sales.orderCount == 4 && sales.averageOrder == 10.5)
    }

    @Test func separatesSellerCurrenciesAndRecognizesRepeatBuyers() {
        let orders = [sale("A", buyer: " BrickFan ", subtotal: 1, currency: "cad"),
                      sale("B", buyer: "brickfan", subtotal: 20), sale("C", buyer: "Another", subtotal: 5, currency: "CAD")]
        let report = Report(orders: orders, period: .quarter, ending: today)
        #expect(report.buyerCount == 2 && report.repeatBuyerCount == 1)
        #expect(report.sales.map(\.currencyCode) == ["CAD", "USD"])
        #expect(report.sales.map(\.subtotal) == [6, 20])
        #expect(report.sales.map(\.averageOrder) == [3, 20])
    }

    @Test func noSales() {
        let report = Report(orders: [], period: .month, ending: today)
        #expect(report.orderCount == 0 && report.sales.isEmpty)
    }

    @Test func unknownCurrencyIsNotAddedToDollarSales() {
        let report = Report(orders: [sale("A"), sale("B", currency: "")], period: .week, ending: today)
        #expect(report.orderCount == 2 && report.missingCurrencyCount == 1)
        #expect(report.sales.map(\.subtotal) == [10])
    }

    @MainActor @Test func downloadsFullPeriodAfterShortOrSingleOrderRefresh() async throws {
        let account = BrickLinkAccount(service: BrickLink.DemoAccountService(), credentials: BrickLink.InMemoryCredentialStore(),
                                       orderCacheURL: nil)
        try await account.signIn(["demo": "demo"])
        try await account.updateOrders(.lastDays(7))
        #expect(account.ordersUpdated(lastDays: 7) != nil && account.ordersUpdated(lastDays: 30) == nil)
        try await account.refreshOrders(lastDays: 30)
        let report = Report(orders: account.orders.value ?? [], period: .month, ending: account.orderDay)
        #expect(report.orderCount == 4)
        let updated = try #require(account.ordersUpdated(lastDays: 30))
        try await account.updateOrders(.id("1"))
        try await account.refreshOrders(lastDays: 7)
        #expect(account.ordersUpdated(lastDays: 30) == updated)
        try await account.signOut()
        #expect(account.ordersUpdated(lastDays: 30) == nil)
        await #expect(throws: BrickLink.AccountError.notSignedIn) { try await account.refreshOrders(lastDays: 30) }
    }
}
