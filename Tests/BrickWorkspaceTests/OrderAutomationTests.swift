import Foundation
import Testing
@testable import BrickWorkspace

/// Status changes and automatic feedback, against the demo account (orders dated from a fixed day).
@MainActor @Suite struct OrderAutomationTests {
    let today = BrickLink.Day(.now)

    func account() async throws -> BrickLinkAccount {
        let account = BrickLinkAccount(service: BrickLink.DemoAccountService(today: today),
                                       credentials: BrickLink.InMemoryCredentialStore(), orderCacheURL: nil)
        try await account.signIn(["demo": "demo"])
        return account
    }

    func order(_ status: BrickLink.Order.Status, in account: BrickLinkAccount) throws -> BrickLink.Order {
        try #require(account.orders(kind: .received, status: [status]).first)
    }

    @Test func setsStatus() async throws {
        let account = try await account()
        try await account.updateOrders(.lastDays(60))
        let packed = try order(.packed, in: account)
        let shipped = try await account.setStatus(.shipped, of: packed)
        #expect(shipped.status == .shipped && shipped.lastUpdated == today)
        #expect(account.orders.value?.first { $0.id == packed.id }?.status == .shipped)
        #expect(account.orders.value?.first { $0.id == packed.id }?.address == packed.address)
    }

    @Test func leavesFeedbackOnceTheBuyerHas() async throws {
        let account = try await account()
        account.automaticFeedback = .init(trigger: .buyerFeedback, comment: "Thanks!", since: today.adding(days: -30))
        try await account.updateOrders(.lastDays(60))
        await account.finishAutomaticFeedback()
        let shipped = try order(.shipped, in: account), completed = try order(.completed, in: account)
        #expect(account.orderFeedback[shipped.id]?.filter(\.isMine).map(\.comment) == ["Thanks!"])
        #expect(account.orderFeedback[completed.id]?.filter(\.isMine).count == 1) // already had the member's
        #expect(account.feedbackLog.done == [shipped.id, completed.id])

        // Shipping another order doesn't rate it: its buyer hasn't left feedback.
        let packed = try order(.packed, in: account)
        try await account.setStatus(.shipped, of: packed)
        await account.finishAutomaticFeedback()
        #expect(account.orderFeedback[packed.id]?.isEmpty == true)
        #expect(!account.feedbackLog.done.contains(packed.id) && account.feedbackLog.checked[packed.id] != nil)
    }

    @Test func leavesFeedbackWhenShipped() async throws {
        let account = try await account()
        account.automaticFeedback = .init(trigger: .shipped, rating: .neutral, comment: "OK", since: today)
        try await account.updateOrders(.lastDays(60))
        await account.finishAutomaticFeedback()
        #expect(account.orderFeedback.isEmpty) // shipped before `since`

        let packed = try order(.packed, in: account)
        try await account.setStatus(.shipped, of: packed)
        await account.finishAutomaticFeedback()
        #expect(account.orderFeedback[packed.id] == [.init(rating: .neutral, comment: "OK", isMine: true,
                                                            date: account.orderFeedback[packed.id]?.first?.date)])
    }

    @Test func triggers() {
        var order = BrickLink.Order(id: "1", kind: .received, date: today.adding(days: -5))
        order.lastUpdated = today.adding(days: -1)
        let since = today.adding(days: -2)
        let received = BrickLink.AutomaticFeedback(trigger: .received, comment: "", since: since)
        let shipped = BrickLink.AutomaticFeedback(trigger: .shipped, comment: "", since: since)
        order.status = .shipped
        #expect(shipped.applies(to: order, today: today) && !received.applies(to: order, today: today))
        order.status = .received
        #expect(received.applies(to: order, today: today))
        order.status = .packed
        #expect(!shipped.applies(to: order, today: today))
        order.status = .shipped
        order.kind = .placed
        #expect(!shipped.applies(to: order, today: today))
        order.kind = .received
        order.lastUpdated = today.adding(days: -3)
        #expect(!shipped.applies(to: order, today: today))
    }
}
