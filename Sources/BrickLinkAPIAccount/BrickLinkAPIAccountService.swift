import BrickLinkAPI
import BrickWorkspace
import Foundation

/// A BrickLink account over BrickLink's official Store API, signed with the member's own API keys
/// (`BrickLinkCredentials`). Reads the store inventory and received/placed orders with their addresses;
/// the API has no carts or wanted lists.
///
/// Orders: BrickLink lists orders without dates, filters or most details, so `orders(_:catalog:)` lists
/// filed and un-filed orders, keeps the ones the query covers and fetches each one's details
/// (`GET orders/{id}`). Details are remembered for the session while an order's status, payment and total
/// stay the same, so periodic refreshes cost about four list requests (BrickLink allows 5,000 a day).
public actor BrickLinkAPIAccountService: BrickLink.AccountService {
    /// Shared with `StoreAPIPriceGuideProvider`, so price guides use the same keys.
    public nonisolated let client: BrickLinkAPIClient

    /// BrickLink accepted the keys in this session.
    public private(set) var isAuthenticated = false
    /// The member's username, learned from their orders (to tell received from placed for `.id` queries).
    private var username: String?
    /// The store's currency, learned from received orders (the inventory API doesn't name it).
    private var storeCurrencyCode: String?
    private var details: [Int: (key: DetailKey, order: OrderSummary)] = [:]

    /// What decides whether remembered order details are still current.
    private struct DetailKey: Hashable {
        var status: String
        var paymentStatus: String?
        var grandTotal: Double?

        init(_ summary: OrderSummary) {
            status = summary.status
            paymentStatus = summary.payment?.status
            grandTotal = summary.cost?.grandTotal?.value
        }
    }

    /// Order details fetched at once.
    static let detailConcurrency = 6

    /// Fills the catalog's gaps from BrickLink (see `CatalogSupplement`); `nil` = never ask.
    public nonisolated let supplementFetcher: CatalogSupplementFetcher?

    /// Unresolved items an import fetches before returning; the rest wait for `fillCatalogGaps`.
    static let importFetchLimit = 100

    public init(client: BrickLinkAPIClient = BrickLinkAPIClient(credentials: .empty), supplement: CatalogSupplement? = nil,
                supplementDailyLimit: Int = 500) {
        self.client = client
        supplementFetcher = supplement.map { CatalogSupplementFetcher(client: client, supplement: $0, dailyLimit: supplementDailyLimit) }
    }

    // MARK: Signing in

    public nonisolated var features: BrickLink.AccountFeatures {
        [.storeInventory, .receivedOrders, .placedOrders, .orderContacts, .orderStatus, .feedback]
    }

    /// The four values of a BrickLink API access token, keyed like `BrickLinkCredentials`' properties.
    public enum Field {
        public static let consumerKey = "consumerKey"
        public static let consumerSecret = "consumerSecret"
        public static let token = "token"
        public static let tokenSecret = "tokenSecret"
    }

    public nonisolated var signInForm: BrickLink.SignInForm {
        .init(
            fields: [
                .init(id: Field.consumerKey, title: String(localized: "Consumer Key"), isSecret: false),
                .init(id: Field.consumerSecret, title: String(localized: "Consumer Secret")),
                .init(id: Field.token, title: String(localized: "Token Value"), isSecret: false),
                .init(id: Field.tokenSecret, title: String(localized: "Token Secret")),
            ],
            instructions: String(localized: """
                On BrickLink, register an API consumer, then add an access token with 0.0.0.0 as its allowed IP \
                address and mask so it works from any network. Paste the consumer key and secret and the token \
                value and secret here.
                """),
            helpTitle: String(localized: "Register on BrickLink"),
            helpURL: URL(string: "https://www.bricklink.com/v2/api/register_consumer.page")!)
    }

    /// JSON of `BrickLinkCredentials`; every value is required.
    public nonisolated func credential(from values: [String: String]) throws -> String {
        func value(_ key: String) -> String { values[key]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        let credentials = BrickLinkCredentials(consumerKey: value(Field.consumerKey), consumerSecret: value(Field.consumerSecret),
                                               token: value(Field.token), tokenSecret: value(Field.tokenSecret))
        guard credentials.isComplete else { throw BrickLink.AccountError.malformedCredentials }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: try encoder.encode(credentials), as: UTF8.self)
    }

    /// The credentials a stored credential holds; `nil` if it isn't one of ours.
    public nonisolated static func credentials(from credential: String) -> BrickLinkCredentials? {
        guard let credentials = try? JSONDecoder().decode(BrickLinkCredentials.self, from: Data(credential.utf8)),
              credentials.isComplete else { return nil }
        return credentials
    }

    public func setCredential(_ credential: String?) async {
        await client.setCredentials(credential.flatMap(Self.credentials(from:)) ?? .empty)
        isAuthenticated = false
        username = nil
        storeCurrencyCode = nil
        details = [:]
    }

    /// Asks for one catalog item, the cheapest signed request.
    public func authenticate() async throws {
        _ = try await call { try await $0.item(typeID: "P", id: "3001") }
    }

    // MARK: Store

    public func storeInventory(catalog: BrickLink.Catalog?) async throws -> BrickLink.XMLImport {
        let items = try await call { try await $0.storeInventory() }
        await fetchUnresolved(items.map(\.item), catalog: catalog)
        var report = BrickLink.ParseReport()
        let lots = items.map { APIMapping.lot($0, catalog: catalog, report: &report) }
        let currency = try await storeCurrency(ifNeeded: !items.isEmpty)
        return BrickLink.XMLImport(lots: lots, currencyCode: currency, report: report, purpose: .store)
    }

    // MARK: Catalog gaps

    /// Items the catalog doesn't have, fetched before lots resolve so the import resolves them. Bounded so an
    /// import stays quick; `fillCatalogGaps` does the rest in the background.
    private func fetchUnresolved(_ references: [BrickLinkAPI.ItemReference], catalog: BrickLink.Catalog?) async {
        guard let fetcher = supplementFetcher, let catalog else { return }
        let keys = references.compactMap { reference in
            reference.typeID.map { BrickLink.ItemKey(typeID: $0, id: reference.no) }
        }.filter { catalog.item(typeID: $0.typeID, id: $0.id) == nil }
        await fetcher.fill(keys, catalog: catalog, limit: Self.importFetchLimit)
    }

    /// Fetches from BrickLink the items `lots` hold that the catalog doesn't have at all (then call `catalog.resolve(&lot)`
    /// again on unresolved lots). Missing weights of items the catalog has are left alone: they'd use up the day's calls.
    /// Each item is fetched once and the supplement stays on this device. `nil` without a supplement.
    @discardableResult
    public nonisolated func fillCatalogGaps(for lots: [BrickLink.Lot], catalog: BrickLink.Catalog,
                                            limit: Int? = nil) async -> CatalogSupplementFetcher.Report? {
        guard let fetcher = supplementFetcher else { return nil }
        let keys = lots.compactMap { lot -> BrickLink.ItemKey? in
            guard case let .unresolved(raw) = lot.reference, let typeID = raw.itemTypeID, !raw.itemID.isEmpty else { return nil }
            return .init(typeID: typeID, id: raw.itemID)
        }
        return await fetcher.fill(keys, catalog: catalog, limit: limit)
    }

    /// The store's currency: the one its received orders are in (the inventory API doesn't say), else USD.
    private func storeCurrency(ifNeeded needed: Bool) async throws -> String {
        if let storeCurrencyCode { return storeCurrencyCode }
        guard needed else { return "USD" }
        let received = try await call { try await $0.orders(.incoming, statuses: ["-PURGED"], filed: false) }
        learn(from: received, direction: .incoming)
        if storeCurrencyCode == nil {
            let filed = try await call { try await $0.orders(.incoming, statuses: ["-PURGED"], filed: true) }
            learn(from: filed, direction: .incoming)
        }
        return storeCurrencyCode ?? "USD"
    }

    // MARK: Orders

    public func orders(_ query: BrickLink.OrderQuery, catalog: BrickLink.Catalog?) async throws -> [BrickLink.Order] {
        switch query {
        case let .id(text):
            guard let id = Int(text.trimmingCharacters(in: .whitespaces).trimmingPrefix("#")) else {
                throw BrickLink.AccountError.notFound(String(localized: "Order #\(text)"))
            }
            let detail = try await call(String(localized: "Order #\(String(id))")) { try await $0.order(id: id) }
            let kind = try await kind(of: detail)
            details[id] = (DetailKey(detail), detail)
            return [APIMapping.order(detail, kind: kind)]
        case let .dates(from, to):
            return try await orders(from: from, to: to)
        case let .lastDays(days):
            let today = BrickLink.Day(.now, in: APIMapping.timeZone)
            return try await orders(from: today.adding(days: -max(days - 1, 0)), to: today)
        }
    }

    private func orders(from: BrickLink.Day, to: BrickLink.Day) async throws -> [BrickLink.Order] {
        let lists = try await call { client in
            try await withThrowingTaskGroup(of: (OrderDirection, [OrderSummary]).self) { group in
                for direction in [OrderDirection.incoming, .outgoing] {
                    for filed in [false, true] {
                        group.addTask { (direction, try await client.orders(direction, statuses: ["-PURGED"], filed: filed)) }
                    }
                }
                return try await group.reduce(into: [(OrderDirection, [OrderSummary])]()) { $0.append($1) }
            }
        }
        var wanted: [(OrderSummary, BrickLink.Order.Kind)] = []
        var seen = Set<Int>()
        for (direction, summaries) in lists {
            learn(from: summaries, direction: direction)
            for summary in summaries where seen.insert(summary.orderId).inserted {
                let day = BrickLink.Day(summary.dateOrdered, in: APIMapping.timeZone)
                guard from <= day, day <= to else { continue }
                wanted.append((summary, direction == .incoming ? .received : .placed))
            }
        }

        // Details of the orders that changed since they were last fetched.
        let stale = wanted.map(\.0).filter { details[$0.orderId]?.key != DetailKey($0) }
        let fetched = try await call { client in
            try await withThrowingTaskGroup(of: (OrderSummary, OrderSummary?).self) { group in
                let fetch: @Sendable (OrderSummary) async throws -> (OrderSummary, OrderSummary?) = { summary in
                    do {
                        return (summary, try await client.order(id: summary.orderId))
                    } catch let BrickLinkAPIClient.APIError.api(code, _, _) where code == 404 {
                        return (summary, nil) // gone since the list: keep the summary
                    }
                }
                var pending = stale.makeIterator()
                for _ in 0 ..< Self.detailConcurrency {
                    if let summary = pending.next() { group.addTask { try await fetch(summary) } }
                }
                var results: [(OrderSummary, OrderSummary?)] = []
                while let result = try await group.next() {
                    results.append(result)
                    if let summary = pending.next() { group.addTask { try await fetch(summary) } }
                }
                return results
            }
        }
        for (summary, detail) in fetched {
            if let detail { details[summary.orderId] = (DetailKey(summary), detail) }
        }
        return wanted.map { summary, kind in
            APIMapping.order(details[summary.orderId].map { $0.key == DetailKey(summary) ? $0.order : summary } ?? summary, kind: kind)
        }
    }

    /// Remembers the username and the store's currency the orders show.
    private func learn(from summaries: [OrderSummary], direction: OrderDirection) {
        guard let first = summaries.first else { return }
        if username == nil { username = direction == .incoming ? first.sellerName : first.buyerName }
        if direction == .incoming, storeCurrencyCode == nil,
           let code = summaries.lazy.compactMap({ $0.cost?.currencyCode }).first(where: { !$0.isEmpty }) {
            storeCurrencyCode = code
        }
    }

    /// Whether the member sold or bought an order, by its seller's name (learning the username first if needed).
    private func kind(of order: OrderSummary) async throws -> BrickLink.Order.Kind {
        if username == nil {
            let received = try await call { try await $0.orders(.incoming, statuses: ["-PURGED"], filed: false) }
            learn(from: received, direction: .incoming)
        }
        if username == nil {
            let placed = try await call { try await $0.orders(.outgoing, statuses: ["-PURGED"], filed: false) }
            learn(from: placed, direction: .outgoing)
        }
        guard let username else { return .received }
        return order.sellerName.caseInsensitiveCompare(username) == .orderedSame ? .received : .placed
    }

    public func inventory(for order: BrickLink.Order, catalog: BrickLink.Catalog?) async throws
        -> (inventory: BrickLink.Inventory, report: BrickLink.ParseReport) {
        guard let id = Int(order.id) else { throw BrickLink.AccountError.notFound(order.title) }
        let batches = try await call(order.title) { try await $0.orderItems(id: id) }
        await fetchUnresolved(batches.joined().map(\.item), catalog: catalog)
        var report = BrickLink.ParseReport()
        let lots = batches.joined().map { APIMapping.lot($0, catalog: catalog, report: &report) }
        let currency = order.currencyCode.isEmpty ? batches.joined().lazy.compactMap(\.currencyCode).first ?? "USD" : order.currencyCode
        var inventory = BrickLink.Inventory(lots: lots, currencyCode: currency)
        inventory.orderID = order.id
        return (inventory, report)
    }

    /// The shipping address and phone from the order's details.
    public func contact(for order: BrickLink.Order) async throws -> (address: String, phone: String)? {
        guard let id = Int(order.id) else { throw BrickLink.AccountError.notFound(order.title) }
        let detail: OrderSummary
        if let remembered = details[id]?.order, remembered.shipping?.address != nil {
            detail = remembered
        } else {
            detail = try await call(order.title) { try await $0.order(id: id) }
            details[id] = (DetailKey(detail), detail)
        }
        return APIMapping.contact(detail)
    }

    // MARK: Order status and feedback

    public func setStatus(_ status: BrickLink.Order.Status, of order: BrickLink.Order) async throws -> BrickLink.Order {
        guard order.kind == .received, let id = Int(order.id) else { throw BrickLink.AccountError.notFound(order.title) }
        try await call(order.title) { try await $0.updateOrderStatus(id: id, to: status.rawValue.uppercased()) }
        details[id] = nil
        return try await orders(.id(order.id), catalog: nil).first ?? order
    }

    public func feedback(for order: BrickLink.Order) async throws -> [BrickLink.Order.Feedback] {
        guard let id = Int(order.id) else { throw BrickLink.AccountError.notFound(order.title) }
        let feedback = try await call(order.title) { try await $0.orderFeedback(id: id) }
        return feedback.map { APIMapping.feedback($0, kind: order.kind) }
    }

    public func leaveFeedback(_ rating: BrickLink.Order.Feedback.Rating, comment: String, on order: BrickLink.Order) async throws {
        guard let id = Int(order.id), let rating = FeedbackRating(rawValue: rating.rawValue) else {
            throw BrickLink.AccountError.notFound(order.title)
        }
        try await call(order.title) { try await $0.postFeedback(orderID: id, rating: rating, comment: comment) }
    }

    // MARK: Plumbing

    /// Runs a request, tracking whether BrickLink accepts the keys and mapping its errors to `AccountError`.
    /// - Parameter name: What a 404 means is gone ("Order #123").
    private func call<T: Sendable>(_ name: String? = nil, _ request: @Sendable (BrickLinkAPIClient) async throws -> T) async throws -> T {
        do {
            let value = try await request(client)
            isAuthenticated = true
            return value
        } catch {
            let mapped = Self.accountError(error, name: name)
            switch mapped {
            case .authenticationFailed?, .notSignedIn?: isAuthenticated = false
            case nil where !(error is BrickLinkAPIClient.APIError): break // offline: nothing learned
            default: isAuthenticated = true // BrickLink answered a signed request
            }
            throw mapped ?? error
        }
    }

    /// The `AccountError` for a client error; `nil` for errors that aren't BrickLink's answer (offline, cancelled).
    static func accountError(_ error: any Error, name: String? = nil) -> BrickLink.AccountError? {
        guard let error = error as? BrickLinkAPIClient.APIError else { return nil }
        switch error {
        case .missingCredentials:
            return .notSignedIn
        case let .api(code, message, description):
            switch code {
            case 401: return .authenticationFailed(description.isEmpty ? message : description)
            case 404: return .notFound(name ?? String(localized: "This"))
            // BrickLink explains what it won't do (a status change it doesn't allow, feedback already left).
            case 400, 403, 409, 422:
                let reason = description.isEmpty ? message : description
                return reason.isEmpty ? .http(code) : .refused(reason)
            default: return .http(code)
            }
        case let .http(code):
            switch code {
            case 401: return .authenticationFailed(HTTPURLResponse.localizedString(forStatusCode: code))
            case 404: return .notFound(name ?? String(localized: "This"))
            default: return .http(code)
            }
        case let .invalidResponse(reason):
            return .invalidResponse(reason)
        }
    }
}

extension BrickLinkCredentials {
    /// No keys (signed out).
    public static let empty = BrickLinkCredentials(consumerKey: "", consumerSecret: "", token: "", tokenSecret: "")
}
