import BrickCore
import Foundation
import os

/// BrickLink's official Store API (`api.bricklink.com/api/store/v1`), signed with the member's own
/// `BrickLinkCredentials`. BrickLink allows 5,000 requests per member per day.
public actor BrickLinkAPIClient {
    public static let baseURL = URL(string: "https://api.bricklink.com/api/store/v1")!

    public enum APIError: Error, LocalizedError, Equatable {
        case missingCredentials
        case http(Int)
        /// BrickLink's `meta` block: code, message, description.
        case api(code: Int, message: String, description: String)
        case invalidResponse(String)

        public var errorDescription: String? {
            switch self {
            case .missingCredentials: String(localized: "BrickLink API credentials are not set up.")
            case let .http(code): "HTTP \(code) (\(HTTPURLResponse.localizedString(forStatusCode: code)))"
            case let .api(code, message, description): String(localized: "BrickLink API error \(code): \(message) \(description)")
            case let .invalidResponse(why): String(localized: "Unexpected response from BrickLink: \(why)")
            }
        }
    }

    public var credentials: BrickLinkCredentials
    private let session: URLSession
    private let baseURL: URL
    private static let log = Logger(subsystem: "BrickKit", category: "BrickLinkAPI")

    public init(credentials: BrickLinkCredentials, session: URLSession = .shared, baseURL: URL = BrickLinkAPIClient.baseURL) {
        self.credentials = credentials
        self.session = session
        self.baseURL = baseURL
    }

    public func setCredentials(_ credentials: BrickLinkCredentials) { self.credentials = credentials }

    // MARK: Catalog

    /// Catalog details of an item (`GET /items/{type}/{no}`).
    public func item(typeID: Character, id: String) async throws -> CatalogItemInfo {
        try await get(itemPath(typeID, id))
    }

    /// The picture of an item in a color (`GET /items/{type}/{no}/images/{color_id}`); 0 for colorless items.
    public func itemImage(typeID: Character, id: String, colorID: UInt32) async throws -> ItemImage {
        try await get(itemPath(typeID, id) + "/images/\(colorID)")
    }

    /// Items this item consists of (`GET /items/{type}/{no}/subsets`), grouped by "match" (alternates share one).
    public func subsets(typeID: Character, id: String, colorID: UInt32? = nil) async throws -> [SubsetEntry] {
        var query: [URLQueryItem] = [.init(name: "break_minifigs", value: "false")]
        if let colorID { query.append(.init(name: "color_id", value: String(colorID))) }
        return try await get(itemPath(typeID, id) + "/subsets", query: query)
    }

    /// One cell of the price guide (`GET /items/{type}/{no}/price`), in USD.
    public func priceGuide(typeID: Character, id: String, colorID: UInt32, guide: PriceGuideType,
                           condition: BrickLink.Condition, vatType: BrickLink.VatType = .excluded) async throws -> PriceGuideReply {
        try await get(itemPath(typeID, id) + "/price", query: [
            .init(name: "color_id", value: String(colorID)),
            .init(name: "guide_type", value: guide.rawValue),
            .init(name: "new_or_used", value: condition == .new ? "N" : "U"),
            .init(name: "currency_code", value: "USD"),
            .init(name: "vat", value: vatType.apiValue),
        ])
    }

    public func colors() async throws -> [ColorInfo] { try await get("colors") }
    public func categories() async throws -> [CategoryInfo] { try await get("categories") }

    // MARK: Store

    /// The member's store inventory (`GET /inventories`).
    public func storeInventory() async throws -> [StoreInventoryItem] { try await get("inventories") }

    /// Orders received (`.incoming`) or placed (`.outgoing`), optionally filtered by status (e.g. `["PAID", "PACKED"]`;
    /// a leading `-` excludes one, e.g. `"-PURGED"`). BrickLink lists either the un-filed orders or (`filed`) the
    /// filed ones, never both. Entries are summaries: `order(id:)` has the rest (shipping, address, all costs).
    public func orders(_ direction: OrderDirection, statuses: [String] = [], filed: Bool) async throws -> [OrderSummary] {
        var query: [URLQueryItem] = [.init(name: "direction", value: direction.rawValue)]
        if !statuses.isEmpty { query.append(.init(name: "status", value: statuses.joined(separator: ","))) }
        query.append(.init(name: "filed", value: filed ? "true" : "false"))
        return try await get("orders", query: query)
    }

    /// Un-filed orders, or (`includingFiled`) only the filed ones: see `orders(_:statuses:filed:)`.
    @available(*, deprecated, renamed: "orders(_:statuses:filed:)", message: "BrickLink's filed=true lists only filed orders")
    public func orders(_ direction: OrderDirection, statuses: [String] = [], includingFiled: Bool = false) async throws -> [OrderSummary] {
        try await orders(direction, statuses: statuses, filed: includingFiled)
    }

    public func order(id: Int) async throws -> OrderSummary { try await get("orders/\(id)") }

    /// The lots of an order, in BrickLink's batches (`GET /orders/{id}/items`).
    public func orderItems(id: Int) async throws -> [[OrderItem]] { try await get("orders/\(id)/items") }

    // MARK: Order updates

    /// Changes an order's status (`PUT /orders/{id}/status`), e.g. `"SHIPPED"`.
    public func updateOrderStatus(id: Int, to status: String) async throws {
        let _: EmptyReply = try await send("PUT", "orders/\(id)/status", body: ["field": "status", "value": status])
    }

    /// Leaves feedback on an order (`POST /feedback`).
    public func postFeedback(orderID: Int, rating: FeedbackRating, comment: String? = nil) async throws {
        var body: [String: Any] = ["order_id": orderID, "rating": rating.rawValue]
        if let comment, !comment.isEmpty { body["comment"] = comment }
        let _: EmptyReply = try await send("POST", "feedback", body: body)
    }

    /// The feedback both parties left on an order (`GET /orders/{id}/feedback`).
    public func orderFeedback(id: Int) async throws -> [Feedback] { try await get("orders/\(id)/feedback") }

    // MARK: Requests

    func itemPath(_ typeID: Character, _ id: String) throws -> String {
        guard let type = BrickLink.apiItemType(typeID) else { throw APIError.invalidResponse("unknown item type \(typeID)") }
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(["/"])) ?? id
        return "items/\(type)/\(encoded)"
    }

    /// A signed GET of `path`, decoding the reply's `data`.
    public func get<T: Decodable & Sendable>(_ path: String, query: [URLQueryItem] = []) async throws -> T {
        try await send("GET", path, query: query)
    }

    /// A signed request with an optional JSON body, decoding the reply's `data`.
    func send<T: Decodable & Sendable>(_ method: String, _ path: String, query: [URLQueryItem] = [], body: [String: Any]? = nil) async throws -> T {
        guard credentials.isComplete else { throw APIError.missingCredentials }
        var components = URLComponents(url: baseURL.appending(path: path, directoryHint: .notDirectory), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw APIError.invalidResponse("bad URL for \(path)") }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        request.setValue(OAuth1.authorizationHeader(method: method, url: url, credentials: credentials), forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        return try Self.decode(data, status: (response as? HTTPURLResponse)?.statusCode ?? 0)
    }

    static func decode<T: Decodable>(_ data: Data, status: Int) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = try? Date(text, strategy: .iso8601) { return date }
            if let date = try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not an ISO 8601 date: \(text)"))
        }
        guard let envelope = try? decoder.decode(Envelope<T>.self, from: data) else {
            // Errors come with a meta block and no (or empty) data.
            if let meta = try? decoder.decode(MetaOnly.self, from: data).meta, !(200 ..< 300).contains(meta.code) {
                throw APIError.api(code: meta.code, message: meta.message, description: meta.description)
            }
            if !(200 ..< 300).contains(status) { throw APIError.http(status) }
            do { _ = try decoder.decode(Envelope<T>.self, from: data) } catch {
                throw APIError.invalidResponse("\(error)")
            }
            throw APIError.invalidResponse("unreadable reply")
        }
        guard (200 ..< 300).contains(envelope.meta.code) else {
            log.error("BrickLink API \(envelope.meta.code): \(envelope.meta.message)")
            throw APIError.api(code: envelope.meta.code, message: envelope.meta.message, description: envelope.meta.description)
        }
        return envelope.data
    }

    struct Meta: Decodable {
        var code: Int
        var message: String
        var description: String
    }

    struct Envelope<T: Decodable>: Decodable {
        var meta: Meta
        var data: T

        enum CodingKeys: String, CodingKey { case meta, data }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            meta = try container.decode(Meta.self, forKey: .meta)
            if T.self == EmptyReply.self { data = EmptyReply() as! T } else { data = try container.decode(T.self, forKey: .data) }
        }
    }

    /// Replies whose `data` is empty or ignored.
    struct EmptyReply: Decodable {
        init() {}
        init(from decoder: any Decoder) throws {}
    }

    struct MetaOnly: Decodable {
        var meta: Meta
    }
}

extension BrickLink.VatType {
    /// The Store API's `vat` parameter: N = excluded, Y = included (EU/UK), O = Norway.
    var apiValue: String {
        switch self {
        case .excluded: "N"
        case .eu, .uk: "Y"
        case .norway: "O"
        }
    }
}
