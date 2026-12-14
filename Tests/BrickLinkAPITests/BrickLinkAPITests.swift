import Foundation
import Testing
@testable import BrickLinkAPI

@Suite struct OAuthTests {
    /// The worked example from Twitter's "Creating a signature" docs.
    @Test func knownSignature() throws {
        let url = try #require(URL(string: "https://api.twitter.com/1.1/statuses/update.json?include_entities=true"))
        let parameters = [
            "status": "Hello Ladies + Gentlemen, a signed OAuth request!",
            "oauth_consumer_key": "xvz1evFS4wEEPTGEFPHBog",
            "oauth_nonce": "kYjzVBB8Y0ZFabxSWbWovY3uYSQ2pTgmZeNu2VS4cg",
            "oauth_signature_method": "HMAC-SHA1",
            "oauth_timestamp": "1318622958",
            "oauth_token": "370773112-GmHxMAgYyLbNEtIKZeRNFsMKPR9EyMZeS9weJAEb",
            "oauth_version": "1.0",
        ]
        let signature = OAuth1.signature(method: "POST", url: url, parameters: parameters,
                                         consumerSecret: "kAcSOqF21Fu85e7zjz7ZN2U4ZRhfV3WpwPAoE3Z7kBw",
                                         tokenSecret: "LswwdoUaIvS8ltyTt5jkRh4J50vUPVVHtR2YPi5kE")
        #expect(signature == "hCtSmYh+iHYCEqBWrE7C7hYmtUk=")
    }

    @Test func headerListsSortedEncodedParameters() throws {
        let url = try #require(URL(string: "https://api.bricklink.com/api/store/v1/items/PART/3001"))
        let header = OAuth1.authorizationHeader(method: "GET", url: url,
                                                credentials: .init(consumerKey: "ck", consumerSecret: "cs", token: "t", tokenSecret: "ts"),
                                                timestamp: Date(timeIntervalSince1970: 1_000), nonce: "n o")
        #expect(header.hasPrefix(#"OAuth oauth_consumer_key="ck", oauth_nonce="n%20o", oauth_signature=""#))
        #expect(header.hasSuffix(#"oauth_timestamp="1000", oauth_token="t", oauth_version="1.0""#))
    }
}

@Suite struct DecodingTests {
    @Test func priceGuideReply() throws {
        let json = #"""
        {"meta":{"description":"OK","message":"OK","code":200},"data":{"item":{"no":"3001","type":"PART"},"new_or_used":"N",
         "currency_code":"USD","min_price":"0.0100","max_price":"1.5000","avg_price":"0.1500","qty_avg_price":"0.1000",
         "unit_quantity":120,"total_quantity":4500,"price_detail":[]}}
        """#
        let reply: PriceGuideReply = try BrickLinkAPIClient.decode(Data(json.utf8), status: 200)
        #expect(reply.item.typeID == "P")
        #expect(reply.stats.lots == 120 && reply.stats.quantity == 4500)
        #expect(reply.stats.quantityAverage == 0.1 && reply.stats.highest == 1.5)
    }

    @Test func errorsCarryMeta() {
        let json = #"{"meta":{"description":"The request is not authorized","message":"BAD_OAUTH_REQUEST","code":401},"data":{}}"#
        #expect(throws: BrickLinkAPIClient.APIError.api(code: 401, message: "BAD_OAUTH_REQUEST", description: "The request is not authorized")) {
            let _: PriceGuideReply = try BrickLinkAPIClient.decode(Data(json.utf8), status: 200)
        }
    }

    @Test func ordersWithDates() throws {
        let json = #"""
        {"meta":{"description":"OK","message":"OK","code":200},"data":[{"order_id":4866,"date_ordered":"2026-11-02T18:04:39.000Z",
         "seller_name":"me","buyer_name":"you","status":"PAID","total_count":12,"unique_count":3,
         "payment":{"method":"PayPal","currency_code":"USD","date_paid":"2026-11-02T18:10:00.000Z","status":"Completed"},
         "cost":{"currency_code":"USD","subtotal":"10.0000","grand_total":"14.5000"}}]}
        """#
        let orders: [OrderSummary] = try BrickLinkAPIClient.decode(Data(json.utf8), status: 200)
        #expect(orders.first?.orderId == 4866)
        #expect(orders.first?.cost?.grandTotal?.value == 14.5)
        #expect(orders.first?.payment?.datePaid != nil)
    }

    @Test func protocolRelativeURLs() {
        #expect(resolveProtocolRelative("//img.bricklink.com/P/5/3001.jpg")?.absoluteString == "https://img.bricklink.com/P/5/3001.jpg")
        #expect(resolveProtocolRelative("") == nil)
    }
}

/// Records the last request and answers `{"meta":OK}`.
final class RecordingURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var last: (method: String, path: String, body: String, authorized: Bool)?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: buffer.count)
                if n <= 0 { break }
                body.append(buffer, count: n)
            }
            stream.close()
        }
        Self.last = (request.httpMethod ?? "", request.url!.path(), String(decoding: body, as: UTF8.self),
                     request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("OAuth ") == true)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(#"{"meta":{"description":"OK","message":"OK","code":200}}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite(.serialized) struct OrderUpdateTests {
    func client() -> BrickLinkAPIClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RecordingURLProtocol.self]
        return BrickLinkAPIClient(credentials: .init(consumerKey: "a", consumerSecret: "b", token: "c", tokenSecret: "d"),
                                  session: URLSession(configuration: configuration),
                                  baseURL: URL(string: "https://stub.test/api/store/v1")!)
    }

    @Test func statusUpdate() async throws {
        try await client().updateOrderStatus(id: 42, to: "SHIPPED")
        let last = try #require(RecordingURLProtocol.last)
        #expect(last.method == "PUT" && last.path == "/api/store/v1/orders/42/status" && last.authorized)
        #expect(last.body == #"{"field":"status","value":"SHIPPED"}"#)
    }

    @Test func feedback() async throws {
        try await client().postFeedback(orderID: 7, rating: .praise, comment: "Thanks!")
        let last = try #require(RecordingURLProtocol.last)
        #expect(last.method == "POST" && last.path == "/api/store/v1/feedback")
        #expect(last.body == #"{"comment":"Thanks!","order_id":7,"rating":0}"#)
    }
}
