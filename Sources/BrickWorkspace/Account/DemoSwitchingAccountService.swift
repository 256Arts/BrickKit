import Foundation
import Synchronization

extension BrickLink {
    /// Wraps an account service so "demo" in any sign-in field signs in to `DemoAccountService` instead.
    /// Used for App Review: reviewers can see the BrickLink features without a BrickLink account.
    public final class DemoSwitchingAccountService: AccountService {
        public let service: any AccountService
        public let demo: DemoAccountService
        private let isUsingDemo = Mutex(false)

        public init(_ service: any AccountService, demo: DemoAccountService = DemoAccountService()) {
            self.service = service
            self.demo = demo
        }

        private var current: any AccountService { isUsingDemo.withLock { $0 } ? demo : service }

        public var features: AccountFeatures { service.features }
        public var signInForm: SignInForm { service.signInForm }

        public func credential(from values: [String: String]) throws -> String {
            if let credential = try? demo.credential(from: values), demo.isDemo(credential) { return credential }
            return try service.credential(from: values)
        }

        public func isDemo(_ credential: String?) -> Bool { demo.isDemo(credential) || service.isDemo(credential) }

        public func setCredential(_ credential: String?) async {
            let usesDemo = demo.isDemo(credential)
            isUsingDemo.withLock { $0 = usesDemo }
            await demo.setCredential(usesDemo ? credential : nil)
            await service.setCredential(usesDemo ? nil : credential)
        }

        public func authenticate() async throws { try await current.authenticate() }
        public var isAuthenticated: Bool { get async { await current.isAuthenticated } }

        public func storeInventory(catalog: Catalog?) async throws -> XMLImport {
            try await current.storeInventory(catalog: catalog)
        }

        public func orders(_ query: OrderQuery, catalog: Catalog?) async throws -> [Order] {
            try await current.orders(query, catalog: catalog)
        }

        public func inventory(for order: Order, catalog: Catalog?) async throws -> (inventory: Inventory, report: ParseReport) {
            try await current.inventory(for: order, catalog: catalog)
        }

        public func contact(for order: Order) async throws -> (address: String, phone: String)? {
            try await current.contact(for: order)
        }

        public func carts() async throws -> [Cart] { try await current.carts() }

        public func inventory(for cart: Cart, catalog: Catalog?) async throws -> (inventory: Inventory, report: ParseReport) {
            try await current.inventory(for: cart, catalog: catalog)
        }

        public func wantedLists() async throws -> [WantedList] { try await current.wantedLists() }

        public func inventory(for wantedList: WantedList, catalog: Catalog?) async throws
            -> (inventory: Inventory, report: ParseReport) {
            try await current.inventory(for: wantedList, catalog: catalog)
        }

        public func setStatus(_ status: Order.Status, of order: Order) async throws -> Order {
            try await current.setStatus(status, of: order)
        }

        public func feedback(for order: Order) async throws -> [Order.Feedback] { try await current.feedback(for: order) }

        public func leaveFeedback(_ rating: Order.Feedback.Rating, comment: String, on order: Order) async throws {
            try await current.leaveFeedback(rating, comment: comment, on: order)
        }
    }
}
