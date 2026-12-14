import Foundation

/// An HTTP/1.1 request, as much of it as the MCP endpoint needs.
struct HTTPRequest: Sendable {
    var method: String
    /// The path without the query.
    var path: String
    /// Lowercased names.
    var headers: [String: String]
    var body = Data()

    subscript(header name: String) -> String? { headers[name.lowercased()] }

    /// Reads the request line and headers ending at `\r\n\r\n`. Returns `nil` when they aren't all there yet;
    /// throws a response to send back when they're malformed.
    static func parseHead(_ buffer: Data) throws(HTTPResponse) -> (request: HTTPRequest, bodyStart: Int, contentLength: Int)? {
        guard let end = buffer.firstRange(of: Data("\r\n\r\n".utf8)) else {
            if buffer.count > maximumHeadSize { throw HTTPResponse(status: 431) }
            return nil
        }
        guard end.lowerBound - buffer.startIndex <= maximumHeadSize else { throw HTTPResponse(status: 431) }
        let head = String(decoding: buffer[buffer.startIndex ..< end.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count == 3, requestLine[2].hasPrefix("HTTP/1.") else { throw HTTPResponse(status: 400) }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { throw HTTPResponse(status: 400) }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[name] = headers[name].map { "\($0), \(value)" } ?? value
        }
        let target = String(requestLine[1])
        let path = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? target
        let request = HTTPRequest(method: String(requestLine[0]).uppercased(), path: path, headers: headers)
        if headers["transfer-encoding"] != nil { throw HTTPResponse(status: 411) }
        let length = try headers["content-length"].map { text throws(HTTPResponse) in
            guard let length = Int(text), length >= 0 else { throw HTTPResponse(status: 400) }
            return length
        } ?? 0
        guard length <= maximumBodySize else { throw HTTPResponse(status: 413) }
        return (request, end.upperBound - buffer.startIndex, length)
    }

    static let maximumHeadSize = 32 * 1024
    static let maximumBodySize = 16 * 1024 * 1024

    /// Whether the client wants the connection kept open (HTTP/1.1's default).
    var keepsAlive: Bool { headers["connection"]?.lowercased().contains("close") != true }
}

struct HTTPResponse: Error, Sendable {
    var status: Int
    var headers: [(String, String)] = []
    var body = Data()

    init(status: Int, headers: [(String, String)] = [], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    static func json(_ body: Data) -> HTTPResponse {
        HTTPResponse(status: 200, headers: [("Content-Type", "application/json")], body: body)
    }

    /// A plain-text error.
    static func error(_ status: Int, _ message: String) -> HTTPResponse {
        HTTPResponse(status: status, headers: [("Content-Type", "text/plain; charset=utf-8")], body: Data(message.utf8))
    }

    var reason: String {
        switch status {
        case 100: "Continue"
        case 200: "OK"
        case 202: "Accepted"
        case 400: "Bad Request"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 411: "Length Required"
        case 413: "Content Too Large"
        case 415: "Unsupported Media Type"
        case 431: "Request Header Fields Too Large"
        case 503: "Service Unavailable"
        default: "Error"
        }
    }

    func data(keepAlive: Bool) -> Data {
        var head = "HTTP/1.1 \(status) \(reason)\r\n"
        for (name, value) in headers { head += "\(name): \(value)\r\n" }
        head += "Content-Length: \(body.count)\r\n"
        head += "Cache-Control: no-store\r\n"
        head += "Connection: \(keepAlive ? "keep-alive" : "close")\r\n\r\n"
        return Data(head.utf8) + body
    }
}

/// The Streamable HTTP transport's single endpoint, `/mcp`: POSTed JSON-RPC messages get JSON answers (no SSE
/// streams). Guards against DNS rebinding: only loopback `Host`s, and only loopback `Origin`s when a browser sends one.
@MainActor
struct MCPEndpoint {
    static let path = "/mcp"
    let server: MCPServer

    func respond(to request: HTTPRequest) async -> HTTPResponse {
        guard Self.isLoopback(host: request[header: "host"]) else {
            return .error(403, "The Host header must name this computer (localhost or 127.0.0.1).")
        }
        if let origin = request[header: "origin"], !Self.isLoopback(origin: origin) {
            return .error(403, "Requests from web pages on other sites aren’t allowed.")
        }
        guard request.path == Self.path else { return .error(404, "The MCP endpoint is \(Self.path).") }
        guard request.method == "POST" else {
            // No server-initiated stream (GET) and no sessions to end (DELETE).
            return HTTPResponse(status: 405, headers: [("Allow", "POST")])
        }
        if let version = request[header: "mcp-protocol-version"], !MCPServer.protocolVersions.contains(version) {
            return .error(400, "Unsupported MCP-Protocol-Version \(version). Supported: \(MCPServer.protocolVersions.joined(separator: ", ")).")
        }
        if let type = request[header: "content-type"], !type.lowercased().hasPrefix("application/json") {
            return .error(415, "Send JSON-RPC messages as application/json.")
        }
        guard let reply = await server.handle(body: request.body) else { return HTTPResponse(status: 202) }
        return .json(reply)
    }

    private static let loopbackHosts: Set<String> = ["localhost", "127.0.0.1", "[::1]", "::1"]

    /// `localhost`, `127.0.0.1` or `[::1]`, with or without a port.
    static func isLoopback(host: String?) -> Bool {
        guard var host = host?.lowercased().trimmingCharacters(in: .whitespaces), !host.isEmpty else { return false }
        if host.hasPrefix("[") {
            guard let close = host.firstIndex(of: "]") else { return false }
            host = String(host[...close])
        } else if let colon = host.lastIndex(of: ":") {
            host = String(host[..<colon])
        }
        return loopbackHosts.contains(host)
    }

    /// An `http(s)://` origin on a loopback host.
    static func isLoopback(origin: String) -> Bool {
        guard let components = URLComponents(string: origin), let scheme = components.scheme?.lowercased(),
              scheme == "http" || scheme == "https", let host = components.host else { return false }
        return loopbackHosts.contains(host.lowercased())
    }
}
