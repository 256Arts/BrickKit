import Foundation
import Observation

/// The user's BrickLink account: sign-in state, store inventory, orders, carts and wanted lists.
///
/// Talks to BrickLink through an `AccountService`, whose credential is kept by a `CredentialStore` (the
/// iCloud Keychain by default). Downloads are single-flight per kind: asking again while one runs joins it.
/// Orders are cached on disk and merged across downloads.
@MainActor @Observable
public final class BrickLinkAccount {
    public enum UpdateStatus: Equatable, Sendable {
        case idle
        case updating
        case failed(String)
    }

    /// Something downloaded from the account, with when and how the last download went.
    public struct Remote<Value: Sendable>: Sendable {
        public internal(set) var value: Value?
        public internal(set) var lastUpdated: Date?
        public internal(set) var status = UpdateStatus.idle
        public var isUpdating: Bool { status == .updating }
    }

    /// A credential is stored (it may not have been checked yet: see `isAuthenticated`).
    public private(set) var isSignedIn = false
    /// Signed in to the service's built-in demo account, which never goes online.
    public private(set) var isDemo = false
    /// BrickLink accepted the credential in this session.
    public private(set) var isAuthenticated = false
    public private(set) var isSigningIn = false
    /// Why the last sign-in failed (cleared by the next success).
    public private(set) var authenticationError: String?

    public private(set) var store = Remote<BrickLink.XMLImport>()
    /// Newest first. Loaded from the on-disk cache at `start()`.
    public private(set) var orders = Remote<[BrickLink.Order]>()
    /// Coverage of the last successful range download this session, independent of single-order refreshes.
    private var lastOrderRange: (dates: ClosedRange<BrickLink.Day>, updated: Date)?
    public private(set) var carts = Remote<[BrickLink.Cart]>()
    public private(set) var wantedLists = Remote<[BrickLink.WantedList]>()
    /// Feedback on orders, by order id, as last fetched (`feedback(for:)`) or left here.
    public private(set) var orderFeedback: [String: [BrickLink.Order.Feedback]] = [:]

    /// Leaves the seller's feedback on received orders by itself (`AutomaticFeedback.swift`); `nil` = never.
    @ObservationIgnored public var automaticFeedback: BrickLink.AutomaticFeedback?

    /// The catalog to resolve downloaded lots against (the workspace's, once loaded).
    @ObservationIgnored public var catalog: @MainActor () async -> BrickLink.Catalog? = { nil }

    @ObservationIgnored public let service: any BrickLink.AccountService
    @ObservationIgnored private let credentials: any BrickLink.CredentialStore
    @ObservationIgnored private let orderCacheURL: URL?
    @ObservationIgnored private var tasks: [AnyKeyPath: Task<any Sendable, any Error>] = [:]
    @ObservationIgnored private var started = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored var feedbackLog = BrickLink.AutomaticFeedbackLog()
    @ObservationIgnored var feedbackTask: Task<Void, Never>?

    /// `Caches/BrickWorkspace/orders.plist`.
    public nonisolated static var defaultOrderCacheURL: URL {
        URL.cachesDirectory.appending(path: "BrickWorkspace/orders.plist")
    }

    /// Next to the order cache: which orders automatic feedback is done with.
    var feedbackLogURL: URL? { orderCacheURL?.deletingLastPathComponent().appending(path: "feedback.plist") }

    func saveFeedbackLog() {
        guard let feedbackLogURL else { return }
        let log = feedbackLog
        Task.detached(priority: .utility) { log.save(to: feedbackLogURL) }
    }

    public init(service: any BrickLink.AccountService,
                credentials: any BrickLink.CredentialStore = BrickLink.KeychainCredentialStore(),
                orderCacheURL: URL? = BrickLinkAccount.defaultOrderCacheURL) {
        self.credentials = credentials
        self.service = service
        self.orderCacheURL = orderCacheURL
    }

    /// What the services can download.
    public var features: BrickLink.AccountFeatures { service.features }

    /// Reads the stored credential and the order cache. Doesn't touch the network.
    public func start() async {
        guard !started else { return }
        started = true
        let credential = try? credentials.credential()
        await service.setCredential(credential)
        isSignedIn = credential != nil
        isDemo = service.isDemo(credential)
        if let orderCacheURL, let cached = await Self.loadOrders(from: orderCacheURL) {
            orders.value = cached.orders
            orders.lastUpdated = cached.updated
        }
        if let feedbackLogURL { feedbackLog = await BrickLink.AutomaticFeedbackLog.load(from: feedbackLogURL) }
    }

    // MARK: Signing in

    /// Checks the sign-in form's `values` (`service.signInForm`) with BrickLink and stores the credential.
    /// One BrickLink rejects is not stored; one that can't be checked right now (offline) is, so it works later.
    public func signIn(_ values: [String: String]) async throws {
        let credential = try service.credential(from: values.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
        await start()
        isSigningIn = true
        defer { isSigningIn = false }
        await service.setCredential(credential)
        do {
            try await service.authenticate()
            authenticationError = nil
        } catch let error as BrickLink.AccountError {
            if case .authenticationFailed = error {
                await service.setCredential(try? credentials.credential())
                await syncAuthentication(error)
                throw error
            }
        } catch {
            // Offline or similar: keep the credential.
        }
        try credentials.setCredential(credential)
        isSignedIn = true
        isDemo = service.isDemo(credential)
        await syncAuthentication(nil)
    }

    /// Forgets the credential and everything downloaded with it (including the order cache).
    public func signOut() async throws {
        for task in tasks.values { task.cancel() }
        tasks = [:]
        try credentials.setCredential(nil)
        await service.setCredential(nil)
        isSignedIn = false
        isAuthenticated = false
        isDemo = false
        authenticationError = nil
        store = .init()
        orders = .init()
        lastOrderRange = nil
        carts = .init()
        wantedLists = .init()
        orderFeedback = [:]
        feedbackTask?.cancel()
        feedbackTask = nil
        feedbackLog = .init()
        await saveTask?.value
        if let orderCacheURL { try? FileManager.default.removeItem(at: orderCacheURL) }
        if let feedbackLogURL { try? FileManager.default.removeItem(at: feedbackLogURL) }
    }

    // MARK: Downloads

    /// Downloads the store inventory (`Store`).
    @discardableResult
    public func updateStore() async throws -> BrickLink.XMLImport {
        try await update(\.store) { service, catalog in try await service.storeInventory(catalog: catalog) }
    }

    /// BrickLink reports order dates in New York; the offline demo uses the device calendar.
    public var orderDay: BrickLink.Day { BrickLink.Day(.now, in: isDemo ? .current : TimeZone(identifier: "America/New_York")!) }

    /// A shorter period or a single-order refresh doesn't establish coverage of the whole view.
    public func ordersUpdated(lastDays days: Int) -> Date? {
        let today = orderDay
        guard days > 0, let lastOrderRange, lastOrderRange.dates.contains(today.adding(days: 1 - days)),
              lastOrderRange.dates.contains(today) else { return nil }
        return lastOrderRange.updated
    }

    /// Analytics and the order list share a cache. Wait for any in-flight order query before
    /// checking coverage, so a concurrent shorter download can't satisfy a longer request.
    public func refreshOrders(lastDays days: Int, force: Bool = false) async throws {
        while orders.isUpdating {
            try Task.checkCancellation()
            for await updating in Observations({ self.orders.isUpdating }) where !updating { break }
        }
        try Task.checkCancellation()
        guard isSignedIn else { throw BrickLink.AccountError.notSignedIn }
        guard features.contains(.receivedOrders) || features.contains(.placedOrders) else { throw BrickLink.AccountError.unsupported }
        if !force, let updated = ordersUpdated(lastDays: days), updated.timeIntervalSinceNow > -15 * 60 { return }
        try await updateOrders(.lastDays(days))
    }

    /// Downloads the orders matching `query` and merges them into `orders`.
    @discardableResult
    public func updateOrders(_ query: BrickLink.OrderQuery = .lastDays(60)) async throws -> [BrickLink.Order] {
        let joining = orders.isUpdating
        let today = orderDay
        let result = try await update(\.orders) { [orders] service, catalog in
            let fetched = try await service.orders(query, catalog: catalog)
            return Self.merge(fetched, into: orders.value ?? [])
        }
        if !joining, let updated = orders.lastUpdated {
            switch query {
            case let .dates(from, to) where from <= to: lastOrderRange = (from...to, updated)
            case let .lastDays(days) where days > 0:
                lastOrderRange = (today.adding(days: 1 - days)...today, updated)
            default: break
            }
        }
        return result
    }

    /// Downloads the list of shopping carts (`Carts`).
    @discardableResult
    public func updateCarts() async throws -> [BrickLink.Cart] {
        try await update(\.carts) { service, _ in try await service.carts() }
    }

    /// Downloads the list of wanted lists (`WantedLists`).
    @discardableResult
    public func updateWantedLists() async throws -> [BrickLink.WantedList] {
        try await update(\.wantedLists) { service, _ in try await service.wantedLists() }
    }

    /// Cached orders, filtered (`nil` = any).
    public func orders(kind: BrickLink.Order.Kind? = nil, status: Set<BrickLink.Order.Status>? = nil,
                       from: BrickLink.Day? = nil, to: BrickLink.Day? = nil) -> [BrickLink.Order] {
        (orders.value ?? []).filter { order in
            (kind == nil || order.kind == kind)
                && (status?.contains(order.status) ?? true)
                && (from.map { order.date >= $0 } ?? true)
                && (to.map { order.date <= $0 } ?? true)
        }
    }

    // MARK: Inventories

    /// The store inventory as a new inventory (downloading it if there's none yet).
    public func storeInventory() async throws -> BrickLink.XMLImport {
        if let value = store.value { return value }
        return try await updateStore()
    }

    /// An order's lots.
    public func inventory(for order: BrickLink.Order) async throws -> (inventory: BrickLink.Inventory, report: BrickLink.ParseReport) {
        try await authenticated { service, catalog in try await service.inventory(for: order, catalog: catalog) }
    }

    public func inventory(for cart: BrickLink.Cart) async throws -> (inventory: BrickLink.Inventory, report: BrickLink.ParseReport) {
        try await authenticated { service, catalog in try await service.inventory(for: cart, catalog: catalog) }
    }

    public func inventory(for wantedList: BrickLink.WantedList) async throws -> (inventory: BrickLink.Inventory, report: BrickLink.ParseReport) {
        try await authenticated { service, catalog in try await service.inventory(for: wantedList, catalog: catalog) }
    }

    /// Fetches the other party's address and phone for an order and caches them. Done on demand
    /// (it can take a page load per order).
    @discardableResult
    public func fetchAddress(for order: BrickLink.Order) async throws -> BrickLink.Order {
        let result = try await authenticated { service, _ in try await service.contact(for: order) }
        var updated = order
        updated.address = result?.address ?? String(localized: "Address not available")
        updated.phone = result?.phone ?? ""
        if var list = orders.value, let index = list.firstIndex(where: { $0.id == order.id }) {
            list[index].address = updated.address
            list[index].phone = updated.phone
            orders.value = list
            saveOrders()
        }
        return updated
    }

    // MARK: Order status and feedback

    /// Changes a received order's status on BrickLink (`.orderStatus`) and updates the cached order.
    @discardableResult
    public func setStatus(_ status: BrickLink.Order.Status, of order: BrickLink.Order) async throws -> BrickLink.Order {
        let changed = try await authenticated { service, _ in try await service.setStatus(status, of: order) }
        let updated = replaceOrder(changed)
        leaveAutomaticFeedback()
        return updated
    }

    /// The feedback both parties left on an order (`.feedback`), remembered in `orderFeedback`.
    @discardableResult
    public func feedback(for order: BrickLink.Order) async throws -> [BrickLink.Order.Feedback] {
        let feedback = try await authenticated { service, _ in try await service.feedback(for: order) }
        orderFeedback[order.id] = feedback
        return feedback
    }

    /// Leaves feedback about an order's other party (`.feedback`).
    public func leaveFeedback(_ rating: BrickLink.Order.Feedback.Rating, comment: String, on order: BrickLink.Order) async throws {
        try await authenticated { service, _ in try await service.leaveFeedback(rating, comment: comment, on: order) }
        orderFeedback[order.id, default: []].append(.init(rating: rating, comment: comment, isMine: true, date: .now))
        feedbackLog.markDone(order.id)
        saveFeedbackLog()
    }

    /// Puts a changed order in the cache (keeping a fetched address).
    @discardableResult
    private func replaceOrder(_ order: BrickLink.Order) -> BrickLink.Order {
        guard var list = orders.value else { return order }
        list = Self.merge([order], into: list)
        orders.value = list
        saveOrders()
        return list.first { $0.id == order.id } ?? order
    }

    // MARK: Plumbing

    private func authenticated<V: Sendable>(_ work: @escaping @Sendable (any BrickLink.AccountService, BrickLink.Catalog?) async throws -> V) async throws -> V {
        await start()
        let catalog = await catalog()
        do {
            let value = try await work(service, catalog)
            await syncAuthentication(nil)
            return value
        } catch {
            await syncAuthentication(error)
            throw error
        }
    }

    private func update<V: Sendable>(_ keyPath: ReferenceWritableKeyPath<BrickLinkAccount, Remote<V>>,
                                     _ fetch: @escaping @Sendable (any BrickLink.AccountService, BrickLink.Catalog?) async throws -> V) async throws -> V {
        if let running = tasks[keyPath] { return try await running.value as! V }
        self[keyPath: keyPath].status = .updating
        let task = Task<any Sendable, any Error> { try await self.authenticated(fetch) }
        tasks[keyPath] = task
        defer { if tasks[keyPath] == task { tasks[keyPath] = nil } }
        do {
            let value = try await task.value as! V
            guard !task.isCancelled else { throw CancellationError() }
            self[keyPath: keyPath].value = value
            self[keyPath: keyPath].lastUpdated = .now
            self[keyPath: keyPath].status = .idle
            if keyPath == \BrickLinkAccount.orders {
                saveOrders()
                leaveAutomaticFeedback()
            }
            return value
        } catch {
            if !task.isCancelled { self[keyPath: keyPath].status = .failed(error.localizedDescription) }
            throw error
        }
    }

    private func syncAuthentication(_ error: (any Error)?) async {
        isAuthenticated = await service.isAuthenticated
        if let error = error as? BrickLink.AccountError {
            switch error {
            case .authenticationFailed, .notSignedIn: authenticationError = error.localizedDescription
            default: break
            }
        } else if error == nil, isAuthenticated {
            authenticationError = nil
        }
    }

    /// New downloads replace cached orders with the same id (keeping a fetched address); newest first.
    public nonisolated static func merge(_ fetched: [BrickLink.Order], into cached: [BrickLink.Order]) -> [BrickLink.Order] {
        var byID = Dictionary(cached.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for var order in fetched {
            if order.address == nil, let old = byID[order.id] {
                order.address = old.address
                order.phone = old.phone
            }
            byID[order.id] = order
        }
        return byID.values.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
    }

    private struct OrderCache: Codable {
        var updated: Date?
        var orders: [BrickLink.Order]
    }

    private func saveOrders() {
        guard let orderCacheURL else { return }
        let cache = OrderCache(updated: orders.lastUpdated, orders: orders.value ?? [])
        let previous = saveTask
        saveTask = Task.detached(priority: .utility) {
            await previous?.value
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            guard let data = try? encoder.encode(cache) else { return }
            try? FileManager.default.createDirectory(at: orderCacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: orderCacheURL, options: .atomic)
        }
    }

    /// Waits for pending order cache writes.
    public func flushOrderCache() async { await saveTask?.value }

    private nonisolated static func loadOrders(from url: URL) async -> OrderCache? {
        await Task.detached(priority: .userInitiated) {
            guard let data = try? Data(contentsOf: url) else { return nil }
            return try? PropertyListDecoder().decode(OrderCache.self, from: data)
        }.value
    }
}
