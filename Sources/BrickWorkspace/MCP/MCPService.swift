import Foundation
import Observation

/// A local Model Context Protocol server, so AI assistants on this computer can search the catalog and work
/// with the workspace's inventories (through `WorkspaceActions`, within `MCPPermissions`).
///
/// It speaks MCP's Streamable HTTP transport at `http://127.0.0.1:<port>/mcp`, listening on the loopback
/// interface only and refusing requests whose `Host` or `Origin` isn't this computer (DNS rebinding).
@MainActor @Observable
public final class MCPService {
    public enum State: Equatable, Sendable {
        case stopped
        case starting
        case running
        /// Couldn't listen (e.g. the port is taken), with a message for people.
        case failed(String)
    }

    public static let defaultPort: UInt16 = 45111

    public private(set) var state = State.stopped
    /// The port it listens (or tries to listen) on.
    public private(set) var port: UInt16?
    public private(set) var permissions: MCPPermissions = []

    /// Where assistants connect, while running.
    public var url: URL? {
        guard state == .running, let port else { return nil }
        return URL(string: "http://127.0.0.1:\(port)\(MCPEndpoint.path)")
    }

    @ObservationIgnored let server: MCPServer
    @ObservationIgnored private var listener: MCPListener?

    public init(workspace: Workspace) {
        server = MCPServer(actions: workspace.actions)
    }

    /// Starts listening on `port`, or restarts if it was listening elsewhere. With the same port, only the
    /// permissions change (connected assistants see the new tool list on their next request).
    public func start(port: UInt16, permissions: MCPPermissions) {
        self.permissions = permissions
        server.permissions = permissions
        if listener != nil, self.port == port, state != .stopped, !isFailed { return }
        stop()
        self.port = port
        state = .starting
        let listener: MCPListener
        do {
            listener = try MCPListener(port: port) { [weak self] request in
                await self?.respond(to: request) ?? .error(503, "The server is stopping.")
            }
        } catch {
            state = .failed(error.localizedDescription)
            return
        }
        self.listener = listener
        listener.start { [weak self, weak listener] event in
            Task { @MainActor in
                // Ignore a listener that has since been replaced.
                guard let self, let listener, self.listener === listener else { return }
                switch event {
                case .ready:
                    self.state = .running
                case let .failed(message):
                    self.state = .failed(message)
                    self.listener = nil
                }
            }
        }
    }

    /// Stops listening and closes every connection.
    public func stop() {
        listener?.cancel()
        listener = nil
        state = .stopped
    }

    private var isFailed: Bool {
        if case .failed = state { true } else { false }
    }

    private func respond(to request: HTTPRequest) async -> HTTPResponse {
        await MCPEndpoint(server: server).respond(to: request)
    }
}
