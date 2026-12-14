import Foundation

extension BrickLink {
    public enum AccountError: Error, Equatable, LocalizedError {
        /// No credentials have been entered.
        case notSignedIn
        /// What was entered can't be a credential for this service (wrong length, missing field…).
        case malformedCredentials
        /// BrickLink rejected the credentials, or the session it handed out.
        case authenticationFailed(String)
        case http(Int)
        /// BrickLink answered with something we can't parse (often an HTML error page).
        case invalidResponse(String)
        /// The order, cart or wanted list isn't in the account (any more).
        case notFound(String)
        /// The account service can't do this (`AccountService.features`).
        case unsupported
        /// BrickLink turned down a change, saying why (e.g. a status it won't change to).
        case refused(String)

        public var errorDescription: String? {
            switch self {
            case .notSignedIn: String(localized: "Not signed in to BrickLink.")
            case .malformedCredentials: String(localized: "These are not valid BrickLink sign-in details.")
            case let .authenticationFailed(reason): String(localized: "BrickLink sign-in failed: \(reason)")
            case let .http(code): "HTTP \(code) (\(HTTPURLResponse.localizedString(forStatusCode: code)))"
            case let .invalidResponse(reason): String(localized: "Unexpected response from BrickLink: \(reason)")
            case let .notFound(name): String(localized: "\(name) is no longer in your BrickLink account.")
            case .unsupported: String(localized: "This isn't available for your BrickLink account.")
            case let .refused(reason): reason
            }
        }
    }

    /// What an `AccountService` can download.
    public struct AccountFeatures: OptionSet, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }

        public static let storeInventory = AccountFeatures(rawValue: 1 << 0)
        public static let receivedOrders = AccountFeatures(rawValue: 1 << 1)
        public static let placedOrders = AccountFeatures(rawValue: 1 << 2)
        /// The other party's address and phone (`AccountService.contact(for:)`).
        public static let orderContacts = AccountFeatures(rawValue: 1 << 3)
        public static let carts = AccountFeatures(rawValue: 1 << 4)
        public static let wantedLists = AccountFeatures(rawValue: 1 << 5)
        /// Changing a received order's status (`AccountService.setStatus(_:of:)`).
        public static let orderStatus = AccountFeatures(rawValue: 1 << 6)
        /// Reading and leaving order feedback (`AccountService.feedback(for:)`, `leaveFeedback(_:comment:on:)`).
        public static let feedback = AccountFeatures(rawValue: 1 << 7)
    }

    /// What the sign-in screen asks for, described by the service so one view serves every service.
    public struct SignInForm: Sendable {
        public struct Field: Identifiable, Hashable, Sendable {
            /// The key in the values passed to `AccountService.credential(from:)`.
            public var id: String
            public var title: String
            public var isSecret: Bool

            public init(id: String, title: String, isSecret: Bool = true) {
                self.id = id
                self.title = title
                self.isSecret = isSecret
            }
        }

        public var fields: [Field]
        /// Where to get the credentials, and what to do there.
        public var instructions: String
        public var helpTitle: String
        public var helpURL: URL

        public init(fields: [Field], instructions: String, helpTitle: String, helpURL: URL) {
            self.fields = fields
            self.instructions = instructions
            self.helpTitle = helpTitle
            self.helpURL = helpURL
        }
    }

    /// One way into a BrickLink account. `BrickLinkAccount` adds state, caching and single-flight
    /// downloads on top; services only talk to BrickLink. The credential is one string (the service
    /// decides its format), kept by a `CredentialStore`.
    public protocol AccountService: Sendable {
        var features: AccountFeatures { get }
        var signInForm: SignInForm { get }

        /// The credential to store for the sign-in form's values; throws `AccountError.malformedCredentials`.
        func credential(from values: [String: String]) throws -> String
        /// Whether `credential` signs in to a built-in demo account that never goes online.
        func isDemo(_ credential: String?) -> Bool
        /// Uses `credential` (`nil` = signed out) from now on, dropping any session.
        func setCredential(_ credential: String?) async
        /// Checks the credential with BrickLink; throws `AccountError.authenticationFailed` if it's rejected.
        func authenticate() async throws
        /// BrickLink accepted the credential in this session.
        var isAuthenticated: Bool { get async }

        func storeInventory(catalog: Catalog?) async throws -> XMLImport
        func orders(_ query: OrderQuery, catalog: Catalog?) async throws -> [Order]
        func inventory(for order: Order, catalog: Catalog?) async throws -> (inventory: Inventory, report: ParseReport)
        /// The other party's address and phone; `nil` if BrickLink doesn't show them.
        func contact(for order: Order) async throws -> (address: String, phone: String)?

        func carts() async throws -> [Cart]
        func inventory(for cart: Cart, catalog: Catalog?) async throws -> (inventory: Inventory, report: ParseReport)
        func wantedLists() async throws -> [WantedList]
        func inventory(for wantedList: WantedList, catalog: Catalog?) async throws -> (inventory: Inventory, report: ParseReport)

        /// Changes a received order's status on BrickLink (`.orderStatus`), which tells the buyer as the website does.
        /// Returns the order as it is now.
        func setStatus(_ status: Order.Status, of order: Order) async throws -> Order
        /// The feedback both parties left on an order (`.feedback`).
        func feedback(for order: Order) async throws -> [Order.Feedback]
        /// Leaves feedback about the order's other party (`.feedback`). BrickLink takes one per party and order.
        func leaveFeedback(_ rating: Order.Feedback.Rating, comment: String, on order: Order) async throws
    }
}

extension BrickLink.AccountService {
    public func isDemo(_ credential: String?) -> Bool { false }
    public func contact(for order: BrickLink.Order) async throws -> (address: String, phone: String)? { nil }
    public func carts() async throws -> [BrickLink.Cart] { throw BrickLink.AccountError.unsupported }
    public func inventory(for cart: BrickLink.Cart, catalog: BrickLink.Catalog?) async throws
        -> (inventory: BrickLink.Inventory, report: BrickLink.ParseReport) { throw BrickLink.AccountError.unsupported }
    public func wantedLists() async throws -> [BrickLink.WantedList] { throw BrickLink.AccountError.unsupported }
    public func inventory(for wantedList: BrickLink.WantedList, catalog: BrickLink.Catalog?) async throws
        -> (inventory: BrickLink.Inventory, report: BrickLink.ParseReport) { throw BrickLink.AccountError.unsupported }
    public func setStatus(_ status: BrickLink.Order.Status, of order: BrickLink.Order) async throws -> BrickLink.Order {
        throw BrickLink.AccountError.unsupported
    }
    public func feedback(for order: BrickLink.Order) async throws -> [BrickLink.Order.Feedback] { throw BrickLink.AccountError.unsupported }
    public func leaveFeedback(_ rating: BrickLink.Order.Feedback.Rating, comment: String, on order: BrickLink.Order) async throws {
        throw BrickLink.AccountError.unsupported
    }
}
