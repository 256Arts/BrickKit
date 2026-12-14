import BrickLinkAPI
import Foundation
import Synchronization
import Testing
@testable import BrickCore
@testable import BrickLinkAPIAccount
@testable import BrickWorkspace

// MARK: - Stub server

/// Answers requests from canned replies, per host so tests can run in parallel.
final class StubURLProtocol: URLProtocol {
    struct Server: Sendable {
        /// Reply body by `path?sorted query` (without the API's base path), with an HTTP status.
        var replies: [String: (Int, String)] = [:]
        var requests: [String] = []
    }

    static let servers = Mutex<[String: Server]>([:])

    /// A client talking to a new stub host.
    static func client(_ replies: [String: (Int, String)], credentials: BrickLinkCredentials = .test) -> (BrickLinkAPIClient, String) {
        let host = "stub-\(UUID().uuidString.lowercased()).test"
        servers.withLock { $0[host] = Server(replies: replies) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        let client = BrickLinkAPIClient(credentials: credentials, session: URLSession(configuration: configuration),
                                        baseURL: URL(string: "https://\(host)/api/store/v1")!)
        return (client, host)
    }

    static func requests(_ host: String) -> [String] { servers.withLock { $0[host]?.requests ?? [] } }

    static func key(_ url: URL) -> String {
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let path = url.path().replacingOccurrences(of: "/api/store/v1/", with: "")
        let query = (components?.queryItems ?? []).map { "\($0.name)=\($0.value ?? "")" }.sorted().joined(separator: "&")
        return query.isEmpty ? path : "\(path)?\(query)"
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url!
        let key = Self.key(url)
        let reply = Self.servers.withLock { servers -> (Int, String)? in
            servers[url.host() ?? ""]?.requests.append(key)
            return servers[url.host() ?? ""]?.replies[key]
        }
        let (status, body) = reply ?? (404, #"{"meta":{"description":"The resource you requested does not exist","message":"RESOURCE_NOT_FOUND","code":404}}"#)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

extension BrickLinkCredentials {
    static let test = BrickLinkCredentials(consumerKey: "ck", consumerSecret: "cs", token: "t", tokenSecret: "ts")
}

/// `{"meta": OK, "data": data}`.
func ok(_ data: String) -> (Int, String) {
    (200, #"{"meta":{"description":"OK","message":"OK","code":200},"data":"# + data + "}")
}

// MARK: - Fixtures (shaped like the API docs' examples)

enum Replies {
    static let catalogItem = ok(#"{"no":"3001","name":"Brick 2 x 4","type":"PART","category_id":5}"#)

    static let inventory = ok(#"""
    [{"inventory_id":50592684,"item":{"no":"3001","name":"Brick 2 x 4","type":"PART","category_id":5},"color_id":5,
      "color_name":"Red","quantity":120,"new_or_used":"N","unit_price":"0.1200","bind_id":0,
      "description":"Clean &amp; shiny","remarks":"A1, B3","bulk":10,"is_retain":true,"is_stock_room":true,
      "stock_room_id":"B","date_created":"2026-11-02T05:00:00.000Z","my_cost":"0.0500","sale_rate":15,
      "tier_quantity1":50,"tier_price1":"0.1000","tier_quantity2":100,"tier_price2":"0.0900",
      "tier_quantity3":0,"tier_price3":"0.0000"},
     {"inventory_id":50592685,"item":{"no":"6020-1","name":"Magic Shop","type":"SET","category_id":65},"color_id":0,
      "quantity":1,"new_or_used":"U","completeness":"B","unit_price":"48.0000","description":"","remarks":"F1",
      "bulk":1,"is_retain":false,"is_stock_room":false,"sale_rate":0},
     {"inventory_id":50592686,"item":{"no":"99999zz","name":"Mystery &#40;Old&#41;","type":"PART","category_id":5},
      "color_id":77,"color_name":"Weird","quantity":3,"new_or_used":"N","unit_price":"1.0000","bulk":1}]
    """#)

    /// A received order's details: the docs' example, plus a phone number and sales tax collected by BrickLink.
    static func orderDetail(_ id: Int, date: String, status: String = "PAID", seller: String = "mystore",
                            buyer: String = "sklee", currency: String = "EUR") -> (Int, String) {
        ok(#"""
        {"order_id":\#(id),"date_ordered":"\#(date)","date_status_changed":"2026-12-11T01:26:55.467Z",
         "seller_name":"\#(seller)","store_name":"skbrickshop","buyer_name":"\#(buyer)","buyer_email":"sklee@fakemail.com",
         "require_insurance":false,"status":"\#(status)","is_invoiced":true,"remarks":"Please &quot;bag&quot; them",
         "total_count":121,"unique_count":2,"total_weight":"1.03","buyer_order_count":2,"is_filed":false,
         "drive_thru_sent":true,"salesTax_collected_by_bl":true,
         "payment":{"method":"PayPal.com","currency_code":"USD","date_paid":"2026-12-10T01:29:28.147Z","status":"Completed"},
         "shipping":{"method_id":17862,"method":"PostBox","tracking_no":"LX123456789KR","tracking_link":"12323132",
           "address":{"name":{"full":"Seulki Lee"},"full":"12 Fake Street\nSeoul 04524","country_code":"UK",
           "phone_number":"+82 2 555 0100"}},
         "cost":{"currency_code":"\#(currency)","subtotal":"10.1210","grand_total":"14.1210","salesTax_collected_by_BL":"1.0000",
           "final_total":"13.1210","etc1":"0.5000","etc2":"0.2500","insurance":"0.1000","shipping":"3.0000",
           "credit":"0.6000","coupon":"0.2500","vat_rate":"19.00","vat_amount":"2.0949"},
         "disp_cost":{"currency_code":"USD","subtotal":"11.0000","grand_total":"15.3500"}}
        """#)
    }

    static func summary(_ id: Int, date: String, status: String, seller: String, buyer: String, total: String = "13.1210") -> String {
        #"""
        {"order_id":\#(id),"date_ordered":"\#(date)","seller_name":"\#(seller)","store_name":"skbrickshop",
         "buyer_name":"\#(buyer)","total_count":121,"unique_count":2,"status":"\#(status)",
         "payment":{"method":"PayPal.com","currency_code":"USD","date_paid":"2026-12-10T01:29:28.147Z","status":"Completed"},
         "cost":{"currency_code":"EUR","subtotal":"10.1210","grand_total":"\#(total)"}}
        """#
    }

    static let orderItems = ok(#"""
    [[{"inventory_id":50133258,"item":{"no":"7644-1","name":"MX-81 Hypersonic Operations Aircraft","type":"SET","categoryID":34},
       "color_id":0,"quantity":1,"new_or_used":"N","completeness":"S","unit_price":"139.9900","unit_price_final":"139.9900",
       "disp_unit_price":"139.9900","disp_unit_price_final":"139.9900","currency_code":"USD","disp_currency_code":"USD",
       "description":"","remarks":""}],
     [{"inventory_id":50592684,"item":{"no":"3001","name":"Brick 2 x 4","type":"PART","category_id":5},"color_id":5,
       "quantity":120,"new_or_used":"N","unit_price":"0.1200","unit_price_final":"0.1000","currency_code":"USD",
       "description":"Clean","remarks":"A1, B3"}]]
    """#)

    static let unauthorized = (401, #"{"meta":{"description":"TOKEN_IP_MISMATCHED: consumer: ck IP: 1.2.3.4","message":"BAD_OAUTH_REQUEST","code":401},"data":{}}"#)
}

/// A catalog with a red 2 x 4 brick and the Magic Shop.
func testCatalog() throws -> BrickLink.Catalog {
    var w = CatalogWriter(generationDate: Date(timeIntervalSince1970: 1_800_000_000))
    w.colors = [
        BrickLink.Color(id: 0, name: "(Not Applicable)", rgb: nil, type: []),
        BrickLink.Color(id: 5, name: "Red", rgb: BrickLink.RGBA(red: 200, green: 0, blue: 0), type: .solid),
    ]
    w.categories = [BrickLink.Category(id: 5, name: "Brick"), BrickLink.Category(id: 65, name: "Town")]
    w.itemTypes = [
        BrickLink.ItemType(code: UInt8(ascii: "P"), name: "Part", hasInventories: false, hasColors: true, hasWeight: true,
                           hasSubConditions: false, categoryIndexes: [0]),
        BrickLink.ItemType(code: UInt8(ascii: "S"), name: "Set", hasInventories: true, hasColors: false, hasWeight: true,
                           hasSubConditions: true, categoryIndexes: [1]),
    ]
    try w.append(BrickLink.CatalogItem(id: "3001", name: "Brick 2 x 4", itemTypeIndex: 0, weight: 2.32, categoryIndexes: [0],
                                       knownColorIndexes: [1]))
    try w.append(BrickLink.CatalogItem(id: "6020-1", name: "Magic Shop", itemTypeIndex: 1, weight: 300, categoryIndexes: [1]))
    let url = FileManager.default.temporaryDirectory.appending(path: "APIAccount-\(UUID()).bkct")
    try w.write(to: url)
    return try BrickLink.Catalog(contentsOf: url)
}

func signedIn(_ replies: [String: (Int, String)]) async throws -> (BrickLinkAPIAccountService, String) {
    let (client, host) = StubURLProtocol.client(replies, credentials: .empty)
    let service = BrickLinkAPIAccountService(client: client)
    let credential = try service.credential(from: ["consumerKey": "ck", "consumerSecret": "cs", "token": "t", "tokenSecret": "ts"])
    await service.setCredential(credential)
    return (service, host)
}

// MARK: - Tests

@Suite struct SignInTests {
    @Test func credentialRoundTrip() throws {
        let service = BrickLinkAPIAccountService()
        let credential = try service.credential(from: ["consumerKey": " ck ", "consumerSecret": "cs", "token": "t", "tokenSecret": "ts"])
        #expect(BrickLinkAPIAccountService.credentials(from: credential) == .test)
        #expect(service.signInForm.fields.map(\.id) == ["consumerKey", "consumerSecret", "token", "tokenSecret"])
        #expect(service.signInForm.helpURL.absoluteString.contains("register_consumer"))
        #expect(service.features == [.storeInventory, .receivedOrders, .placedOrders, .orderContacts, .orderStatus, .feedback])
        #expect(!service.isDemo(credential))
    }

    @Test func malformedCredentials() {
        let service = BrickLinkAPIAccountService()
        #expect(throws: BrickLink.AccountError.malformedCredentials) {
            try service.credential(from: ["consumerKey": "ck", "consumerSecret": "cs", "token": "  ", "tokenSecret": "ts"])
        }
        #expect(throws: BrickLink.AccountError.malformedCredentials) { try service.credential(from: [:]) }
        #expect(BrickLinkAPIAccountService.credentials(from: "nonsense") == nil)
    }

    @Test func authenticates() async throws {
        let (service, host) = try await signedIn(["items/PART/3001": Replies.catalogItem])
        #expect(await !service.isAuthenticated)
        try await service.authenticate()
        #expect(await service.isAuthenticated)
        #expect(StubURLProtocol.requests(host) == ["items/PART/3001"])

        await service.setCredential(nil)
        #expect(await !service.isAuthenticated)
        await #expect(throws: BrickLink.AccountError.notSignedIn) { try await service.authenticate() }
    }

    @Test func rejectedKeys() async throws {
        let (service, _) = try await signedIn(["items/PART/3001": Replies.unauthorized])
        await #expect(throws: BrickLink.AccountError.authenticationFailed("TOKEN_IP_MISMATCHED: consumer: ck IP: 1.2.3.4")) {
            try await service.authenticate()
        }
        #expect(await !service.isAuthenticated)
        await #expect(throws: BrickLink.AccountError.self) { try await service.storeInventory(catalog: nil) }
    }

    @Test func sharesTheClient() async throws {
        let (service, _) = try await signedIn([:])
        #expect(await service.client.credentials == .test)
        await service.setCredential("{}")
        #expect(await service.client.credentials == .empty)
    }
}

@Suite struct StoreInventoryTests {
    @Test func mapsLots() async throws {
        let (service, host) = try await signedIn([
            "inventories": Replies.inventory,
            "orders?direction=in&filed=false&status=-PURGED": ok("[" + Replies.summary(1, date: "2026-12-01T10:00:00.000Z",
                                                                                     status: "PAID", seller: "mystore", buyer: "a") + "]"),
        ])
        let catalog = try testCatalog()
        let result = try await service.storeInventory(catalog: catalog)
        #expect(result.purpose == .store && result.currencyCode == "EUR")
        #expect(result.lots.count == 3 && result.report.invalidLotCount == 1)

        let brick = result.lots[0]
        #expect(brick.item?.id == "3001" && brick.color?.id == 5)
        #expect(brick.quantity == 120 && brick.price == 0.12 && brick.condition == .new && brick.subCondition == .none)
        #expect(brick.comments == "Clean & shiny" && brick.remarks == "A1, B3")
        #expect(brick.bulkQuantity == 10 && brick.sale == 15 && brick.retain && brick.stockroom == .b && brick.cost == 0.05)
        #expect(brick.tierPrices.first == .init(quantity: 50, price: 0.1) && brick.tierPrices.second == .init(quantity: 100, price: 0.09))
        #expect(brick.tierPrices.third.quantity == 0)
        #expect(brick.lotID == 50_592_684 && brick.dateAdded != nil)

        let set = result.lots[1]
        #expect(set.item?.id == "6020-1" && set.condition == .used && set.subCondition == .incomplete && set.stockroom == .none)

        let unknown = result.lots[2]
        #expect(unknown.isIncomplete && unknown.itemID == "99999zz" && unknown.itemName == "Mystery (Old)")
        #expect(unknown.colorID == 77 && unknown.colorName == "Weird" && unknown.itemTypeID == "P")

        // The currency is learned once.
        _ = try await service.storeInventory(catalog: nil)
        #expect(StubURLProtocol.requests(host).count { $0.hasPrefix("orders") } == 1)
    }

    @Test func withoutCatalogOrOrders() async throws {
        let (service, _) = try await signedIn(["inventories": Replies.inventory,
                                               "orders?direction=in&filed=false&status=-PURGED": ok("[]"),
                                               "orders?direction=in&filed=true&status=-PURGED": ok("[]")])
        let result = try await service.storeInventory(catalog: nil)
        #expect(result.currencyCode == "USD" && result.lots.allSatisfy(\.isIncomplete) && result.report.invalidLotCount == 0)
    }
}

@Suite struct OrderTests {
    static let today = BrickLink.Day(.now, in: APIMapping.timeZone)

    /// An ISO timestamp at noon New York time, `days` ago.
    static func date(daysAgo days: Int) -> String {
        let date = today.adding(days: -days).date(in: APIMapping.timeZone).addingTimeInterval(12 * 3600)
        return date.formatted(.iso8601)
    }

    static func replies() -> [String: (Int, String)] {
        [
            "orders?direction=in&filed=false&status=-PURGED": ok("[" + [
                Replies.summary(100, date: date(daysAgo: 0), status: "PAID", seller: "mystore", buyer: "sklee"),
                Replies.summary(101, date: date(daysAgo: 45), status: "PENDING", seller: "mystore", buyer: "old"),
            ].joined(separator: ",") + "]"),
            "orders?direction=in&filed=true&status=-PURGED": ok("[" + Replies.summary(102, date: date(daysAgo: 3), status: "COMPLETED",
                                                                                     seller: "mystore", buyer: "filed") + "]"),
            "orders?direction=out&filed=false&status=-PURGED": ok("[" + Replies.summary(200, date: date(daysAgo: 1), status: "SHIPPED",
                                                                                       seller: "otherstore", buyer: "mystore") + "]"),
            "orders?direction=out&filed=true&status=-PURGED": ok("[]"),
            "orders/100": Replies.orderDetail(100, date: date(daysAgo: 0)),
            "orders/101": Replies.orderDetail(101, date: date(daysAgo: 45), status: "PENDING", buyer: "old"),
            "orders/102": Replies.orderDetail(102, date: date(daysAgo: 3), status: "COMPLETED", buyer: "filed"),
            "orders/200": Replies.orderDetail(200, date: date(daysAgo: 1), status: "SHIPPED", seller: "otherstore", buyer: "mystore"),
            "orders/100/items": Replies.orderItems,
        ]
    }

    @Test func mapsEveryField() async throws {
        let (service, _) = try await signedIn(Self.replies())
        let orders = try await service.orders(.lastDays(7), catalog: nil)
        let order = try #require(orders.first { $0.id == "100" })
        #expect(order.kind == .received && order.date == Self.today && order.otherParty == "sklee" && order.status == .paid)
        #expect(order.lastUpdated == BrickLink.Day(year: 2026, month: 12, day: 10))
        #expect(order.subtotal == 10.121 && order.shipping == 3 && order.insurance == 0.1)
        #expect(order.additionalCharge1 == 0.5 && order.additionalCharge2 == 0.25 && order.credit == 0.6 && order.coupon == 0.25)
        #expect(order.salesTax == 1 && order.grandTotal == 13.121 && order.finalTotal == 14.121)
        #expect(order.vatCollectedByBrickLink == 2.0949 && order.vatChargedBySeller == 0)
        #expect(order.currencyCode == "EUR" && order.paymentCurrencyCode == "USD")
        #expect(order.lotCount == 2 && order.itemCount == 121)
        #expect(order.paymentMethod == "PayPal.com" && order.paymentStatus == "Completed")
        #expect(order.paymentDate == BrickLink.Day(year: 2026, month: 12, day: 9)) // 01:29 UTC = the evening before in New York
        #expect(order.remarks == "Please \"bag\" them" && order.trackingNumbers == "LX123456789KR")
        #expect(order.countryCode == "GB")
        #expect(order.address == "Seulki Lee\n12 Fake Street\nSeoul 04524" && order.phone == "+82 2 555 0100")

        let placed = try #require(orders.first { $0.id == "200" })
        #expect(placed.kind == .placed && placed.otherParty == "otherstore" && placed.status == .shipped)
    }

    @Test func filtersByQuery() async throws {
        let (service, host) = try await signedIn(Self.replies())
        #expect(Set(try await service.orders(.lastDays(7), catalog: nil).map(\.id)) == ["100", "102", "200"])
        #expect(try await service.orders(.lastDays(1), catalog: nil).map(\.id) == ["100"])
        let older = try await service.orders(.dates(from: Self.today.adding(days: -60), to: Self.today.adding(days: -2)), catalog: nil)
        #expect(Set(older.map(\.id)) == ["101", "102"])
        // Unchanged orders' details aren't fetched again.
        #expect(StubURLProtocol.requests(host).count { $0 == "orders/100" } == 1)
        #expect(StubURLProtocol.requests(host).count { $0 == "orders/102" } == 1)
    }

    @Test func byID() async throws {
        let (service, host) = try await signedIn(Self.replies())
        let received = try await service.orders(.id("#100"), catalog: nil)
        #expect(received.map(\.id) == ["100"] && received.first?.kind == .received)
        let placed = try await service.orders(.id("200"), catalog: nil)
        #expect(placed.first?.kind == .placed && placed.first?.otherParty == "otherstore")
        #expect(StubURLProtocol.requests(host).count { $0.hasPrefix("orders?") } == 1) // learned the username once
        await #expect(throws: BrickLink.AccountError.notFound("Order #999")) { try await service.orders(.id("999"), catalog: nil) }
    }

    @Test func lotsAndContact() async throws {
        let (service, host) = try await signedIn(Self.replies())
        let catalog = try testCatalog()
        let order = try #require(try await service.orders(.id("100"), catalog: nil).first)
        let (inventory, report) = try await service.inventory(for: order, catalog: catalog)
        #expect(inventory.orderID == "100" && inventory.currencyCode == "EUR")
        #expect(inventory.lots.count == 2 && report.invalidLotCount == 1)
        let set = inventory.lots[0], brick = inventory.lots[1]
        #expect(set.isIncomplete && set.itemID == "7644-1" && set.subCondition == .sealed && set.price == 139.99)
        #expect(brick.item?.id == "3001" && brick.price == 0.1 && brick.remarks == "A1, B3" && brick.lotID == 50_592_684)

        let contact = try #require(try await service.contact(for: order))
        #expect(contact.address.hasPrefix("Seulki Lee\n") && contact.phone == "+82 2 555 0100")
        #expect(StubURLProtocol.requests(host).count { $0 == "orders/100" } == 1) // remembered
        let existential: any BrickLink.AccountService = service
        #expect(try await existential.contact(for: order) != nil)
        await #expect(throws: BrickLink.AccountError.unsupported) { try await existential.carts() }
    }

    @Test func errorsMapToAccountErrors() {
        typealias APIError = BrickLinkAPIClient.APIError
        #expect(BrickLinkAPIAccountService.accountError(APIError.missingCredentials) == .notSignedIn)
        #expect(BrickLinkAPIAccountService.accountError(APIError.api(code: 401, message: "BAD_OAUTH_REQUEST", description: "")) ==
            .authenticationFailed("BAD_OAUTH_REQUEST"))
        #expect(BrickLinkAPIAccountService.accountError(APIError.api(code: 404, message: "", description: ""), name: "Order #1") ==
            .notFound("Order #1"))
        #expect(BrickLinkAPIAccountService.accountError(APIError.api(code: 500, message: "", description: "")) == .http(500))
        #expect(BrickLinkAPIAccountService.accountError(APIError.http(503)) == .http(503))
        #expect(BrickLinkAPIAccountService.accountError(APIError.invalidResponse("x")) == .invalidResponse("x"))
        #expect(BrickLinkAPIAccountService.accountError(URLError(.notConnectedToInternet)) == nil)
    }

    @Test func entities() {
        #expect(APIMapping.text("A &amp; B &lt;1&gt; &#40;x&#41; &#x41; &bogus; & end") == "A & B <1> (x) A &bogus; & end")
        #expect(APIMapping.typeName("ORIGINAL_BOX") == "Original Box")
    }
}

@Suite struct OrderUpdateServiceTests {
    func replies() -> [String: (Int, String)] {
        var replies = OrderTests.replies()
        replies["orders/100/status"] = ok("{}")
        replies["orders/100/feedback"] = ok(#"""
        [{"feedback_id":1,"order_id":100,"from":"sklee","to":"mystore","date_rated":"2026-12-11T01:26:55.467Z",
          "rating":0,"rating_of_bs":"S","comment":"Great seller"}]
        """#)
        replies["feedback"] = (400, #"{"meta":{"description":"You already left feedback for this order","message":"INVALID_REQUEST","code":400}}"#)
        return replies
    }

    @Test func setsStatusAndReadsFeedback() async throws {
        let (service, host) = try await signedIn(replies())
        let order = try #require(try await service.orders(.id("100"), catalog: nil).first)
        let updated = try await service.setStatus(.shipped, of: order)
        #expect(updated.id == "100")
        #expect(StubURLProtocol.requests(host).filter { $0.hasPrefix("orders/100") } == ["orders/100", "orders/100/status", "orders/100"])

        let feedback = try await service.feedback(for: order)
        #expect(feedback == [.init(rating: .praise, comment: "Great seller", isMine: false, date: feedback.first?.date)])
        #expect(feedback.first?.date != nil)
        // BrickLink's reason comes through.
        await #expect(throws: BrickLink.AccountError.refused("You already left feedback for this order")) {
            try await service.leaveFeedback(.praise, comment: "Thanks", on: order)
        }
    }
}
