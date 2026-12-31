import CryptoKit
import Foundation

/// The four permanent tokens a BrickLink member registers under My Account → API ("one-legged" OAuth 1.0a:
/// no handshake, every request is signed with HMAC-SHA1). Store them in the Keychain, never in source.
public struct BrickLinkCredentials: Codable, Hashable, Sendable {
    public var consumerKey: String
    public var consumerSecret: String
    public var token: String
    public var tokenSecret: String

    public init(consumerKey: String, consumerSecret: String, token: String, tokenSecret: String) {
        self.consumerKey = consumerKey
        self.consumerSecret = consumerSecret
        self.token = token
        self.tokenSecret = tokenSecret
    }

    public var isComplete: Bool { ![consumerKey, consumerSecret, token, tokenSecret].contains(where: \.isEmpty) }
}

/// OAuth 1.0a request signing (RFC 5849, HMAC-SHA1).
public enum OAuth1 {
    /// The `Authorization` header for a request. `parameters` are extra signed parameters (form body fields);
    /// query items of `url` are always signed.
    public static func authorizationHeader(method: String, url: URL, credentials: BrickLinkCredentials,
                                           parameters: [String: String] = [:],
                                           timestamp: Date = .now, nonce: String = UUID().uuidString) -> String {
        var oauth: [String: String] = [
            "oauth_consumer_key": credentials.consumerKey,
            "oauth_token": credentials.token,
            "oauth_signature_method": "HMAC-SHA1",
            "oauth_timestamp": String(Int(timestamp.timeIntervalSince1970)),
            "oauth_nonce": nonce,
            "oauth_version": "1.0",
        ]
        oauth["oauth_signature"] = signature(method: method, url: url, parameters: oauth.merging(parameters) { a, _ in a },
                                             consumerSecret: credentials.consumerSecret, tokenSecret: credentials.tokenSecret)
        return "OAuth " + oauth.sorted { $0.key < $1.key }
            .map { "\(percentEncoded($0.key))=\"\(percentEncoded($0.value))\"" }
            .joined(separator: ", ")
    }

    /// RFC 3986 percent-encoding: everything outside the unreserved set is escaped.
    public static func percentEncoded(_ string: String) -> String {
        string.addingPercentEncoding(withAllowedCharacters: unreserved) ?? string
    }

    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    /// METHOD & encoded(base URL) & encoded(sorted, encoded parameters incl. the URL's query).
    public static func signatureBaseString(method: String, url: URL, parameters: [String: String]) -> String {
        var pairs = parameters.map { (percentEncoded($0.key), percentEncoded($0.value)) }
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        for item in components.queryItems ?? [] {
            pairs.append((percentEncoded(item.name), percentEncoded(item.value ?? "")))
        }
        let parameterString = pairs.sorted { $0.0 == $1.0 ? $0.1 < $1.1 : $0.0 < $1.0 }
            .map { "\($0.0)=\($0.1)" }
            .joined(separator: "&")
        components.query = nil
        components.fragment = nil
        return [method.uppercased(), percentEncoded(components.url!.absoluteString), percentEncoded(parameterString)]
            .joined(separator: "&")
    }

    public static func signature(method: String, url: URL, parameters: [String: String],
                                 consumerSecret: String, tokenSecret: String) -> String {
        let base = signatureBaseString(method: method, url: url, parameters: parameters)
        let key = SymmetricKey(data: Data((percentEncoded(consumerSecret) + "&" + percentEncoded(tokenSecret)).utf8))
        return Data(HMAC<Insecure.SHA1>.authenticationCode(for: Data(base.utf8), using: key)).base64EncodedString()
    }
}
