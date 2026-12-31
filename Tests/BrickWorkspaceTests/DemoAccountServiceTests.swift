import Foundation
import Testing
@testable import BrickWorkspace

@Suite struct DemoAccountServiceTests {
    @Test func signsInWithDemo() async throws {
        let service = BrickLink.DemoAccountService()
        #expect(try service.credential(from: ["demo": " Demo "]) == "demo")
        #expect(try service.credential(from: ["consumerKey": "x", "token": "demo"]) == "demo")
        #expect(throws: BrickLink.AccountError.malformedCredentials) { try service.credential(from: ["demo": "nope"]) }
        #expect(service.isDemo("demo") && !service.isDemo("{}") && !service.isDemo(nil))

        #expect(await !service.isAuthenticated)
        await #expect(throws: BrickLink.AccountError.notSignedIn) { try await service.authenticate() }
        await service.setCredential("demo")
        try await service.authenticate()
        #expect(await service.isAuthenticated)
        #expect(service.features == [.storeInventory, .receivedOrders, .placedOrders, .orderContacts, .carts, .wantedLists, .orderStatus, .feedback])
    }

    @Test func everythingHasData() async throws {
        let brick = BrickLink.PriceGuide.Key(itemTypeID: "P", itemID: "3001", colorID: 5)
        let other = BrickLink.PriceGuide.Key(itemTypeID: "S", itemID: "10297-1", colorID: 0)
        let guides = try await DemoPriceGuideProvider().priceGuides(for: [brick, other], vatType: .excluded)
        let listed = try #require(guides[brick])[.recentSales, .new].quantityAverage
        #expect(listed > 0.09 && listed < 0.17)   // around the store's 0.12
        #expect(try #require(guides[other])[.current, .used].average > 0)

        let service = BrickLink.DemoAccountService()
        await service.setCredential("demo")

        let store = try await service.storeInventory(catalog: nil)
        #expect(store.lots.count >= 20 && store.purpose == .store && store.currencyCode == "USD")
        #expect(store.lots.allSatisfy { $0.quantity > 0 && $0.lotID != 0 && !$0.itemName.isEmpty && $0.isIncomplete })
        #expect(store.lots.contains { $0.remarks.contains(", ") })

        let orders = try await service.orders(.lastDays(60), catalog: nil)
        let received = orders.filter { $0.kind == .received }
        #expect(received.count == 8 && orders.count { $0.kind == .placed } == 2)
        let fulfillment: Set<BrickLink.Order.Status> = [.pending, .updated, .processing, .ready, .paid, .packed, .shipped, .completed]
        #expect(Set(received.map(\.status)) == fulfillment)
        #expect(Set(received.map(\.countryCode)).count >= 5)
        for order in orders {
            let (inventory, _) = try await service.inventory(for: order, catalog: nil)
            #expect(!inventory.lots.isEmpty && inventory.orderID == order.id)
            #expect(order.lotCount == inventory.lots.count && order.grandTotal >= order.subtotal && order.subtotal > 0)
        }
        let contact = try #require(try await service.contact(for: received[0]))
        #expect(!contact.address.isEmpty && !contact.phone.isEmpty)
        let existential: any BrickLink.AccountService = service
        #expect(try await existential.contact(for: received[0]) != nil)
        #expect(try await existential.carts().count == 2)
        #expect(try await service.orders(.id(received[0].id), catalog: nil).map(\.id) == [received[0].id])

        let carts = try await service.carts()
        #expect(carts.count == 2)
        for cart in carts { #expect(try await !service.inventory(for: cart, catalog: nil).inventory.lots.isEmpty) }

        let lists = try await service.wantedLists()
        #expect(lists.count == 2)
        for list in lists {
            let lots = try await service.inventory(for: list, catalog: nil).inventory.lots
            #expect(!lots.isEmpty && lots.allSatisfy { $0.condition == .any })
        }
    }

    @Test func ordersAreRecent() async throws {
        let today = BrickLink.Day(.now)
        let service = BrickLink.DemoAccountService()
        await service.setCredential("demo")
        let orders = try await service.orders(.lastDays(30), catalog: nil)
        #expect(orders.count == 10)
        #expect(orders.allSatisfy { $0.date <= today && $0.date >= today.adding(days: -30) })
        #expect(orders.contains { $0.date == today })
        #expect(try await service.orders(.lastDays(1), catalog: nil).allSatisfy { $0.date == today })

        // Pinned to another day, everything moves with it.
        let past = BrickLink.Day(year: 2025, month: 6, day: 1)
        let pinned = BrickLink.DemoAccountService(today: past)
        await pinned.setCredential("demo")
        let old = try await pinned.orders(.dates(from: past.adding(days: -60), to: past), catalog: nil)
        #expect(old.count == 10 && old.map(\.date).max() == past)
    }

    @Test func refusesOtherCredentials() async {
        let service = BrickLink.DemoAccountService()
        await service.setCredential("{\"token\":\"x\"}")
        await #expect(throws: BrickLink.AccountError.self) { try await service.storeInventory(catalog: nil) }
        #expect(await !service.isAuthenticated)
    }
}
