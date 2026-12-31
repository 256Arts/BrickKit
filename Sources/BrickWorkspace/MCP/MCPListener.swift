import Foundation
import Network
import Synchronization

/// A plain HTTP/1.1 server on the loopback interface (127.0.0.1 only), one request at a time per connection.
final class MCPListener: Sendable {
    enum Event: Sendable {
        case ready
        case failed(String)
    }

    typealias Responder = @Sendable (HTTPRequest) async -> HTTPResponse

    private let listener: NWListener
    private let queue = DispatchQueue(label: "BrickWorkspace.MCPListener")
    private let connections = Mutex<[ObjectIdentifier: NWConnection]>([:])
    private let respond: Responder

    init(port: UInt16, respond: @escaping Responder) throws {
        guard let port = NWEndpoint.Port(rawValue: port), port != .any else { throw NWError.posix(.EINVAL) }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
        parameters.acceptLocalOnly = true
        parameters.allowLocalEndpointReuse = true
        listener = try NWListener(using: parameters)
        self.respond = respond
    }

    /// Starts listening; `events` hears when it's ready or why it failed.
    func start(events: @escaping @Sendable (Event) -> Void) {
        listener.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                events(.ready)
            case let .failed(error), let .waiting(error):
                events(.failed(Self.message(for: error, port: self?.listener.parameters.requiredLocalEndpoint)))
                self?.cancel()
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.start(queue: queue)
    }

    func cancel() {
        listener.stateUpdateHandler = nil
        listener.newConnectionHandler = nil
        listener.cancel()
        let open = connections.withLock { connections in
            defer { connections = [:] }
            return Array(connections.values)
        }
        open.forEach { $0.cancel() }
    }

    private func accept(_ connection: NWConnection) {
        let key = ObjectIdentifier(connection)
        connections.withLock { $0[key] = connection }
        connection.start(queue: queue)
        let respond = respond
        Task { [weak self] in
            await Self.serve(connection, respond: respond)
            connection.cancel()
            self?.connections.withLock { _ = $0.removeValue(forKey: key) }
        }
    }

    /// Reads requests and answers them until the client closes the connection, asks to, or sends something malformed.
    private static func serve(_ connection: NWConnection, respond: Responder) async {
        var buffer = Data()
        do {
            while true {
                var head: (request: HTTPRequest, bodyStart: Int, contentLength: Int)?
                do {
                    while true {
                        head = try HTTPRequest.parseHead(buffer)
                        if head != nil { break }
                        guard let chunk = try await connection.receiveChunk() else { return }
                        buffer += chunk
                    }
                } catch let response as HTTPResponse {
                    try await connection.sendData(response.data(keepAlive: false))
                    return
                }
                guard let head else { return }
                var request = head.request
                let bodyStart = head.bodyStart, length = head.contentLength
                if request[header: "expect"]?.lowercased() == "100-continue", buffer.count - bodyStart < length {
                    try await connection.sendData(Data("HTTP/1.1 100 Continue\r\n\r\n".utf8))
                }
                while buffer.count - bodyStart < length {
                    guard let chunk = try await connection.receiveChunk() else { return }
                    buffer += chunk
                }
                let start = buffer.startIndex + bodyStart
                request.body = Data(buffer[start ..< start + length])
                buffer = Data(buffer[(start + length)...])
                let response = await respond(request)
                try await connection.sendData(response.data(keepAlive: request.keepsAlive))
                if !request.keepsAlive { return }
            }
        } catch {
            // The client went away.
        }
    }

    private static func message(for error: NWError, port: NWEndpoint?) -> String {
        if case .posix(.EADDRINUSE) = error {
            if case let .hostPort(_, port)? = port {
                return String(localized: "Port \(String(port.rawValue)) is in use by another app. Choose another port.")
            }
            return String(localized: "The port is in use by another app. Choose another port.")
        }
        return error.localizedDescription
    }
}

extension NWConnection {
    /// The next bytes received; `nil` once the client has closed its side.
    fileprivate func receiveChunk() async throws -> Data? {
        try await withCheckedThrowingContinuation { continuation in
            receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, isComplete, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else if isComplete {
                    continuation.resume(returning: nil)
                } else {
                    continuation.resume(returning: Data())
                }
            }
        }
    }

    fileprivate func sendData(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }
}
