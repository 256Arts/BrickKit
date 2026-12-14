import Foundation

/// The Model Context Protocol over JSON-RPC 2.0, independent of the transport: lifecycle (`initialize`,
/// `notifications/initialized`), `ping`, and tools (`tools/list`, `tools/call`) backed by `WorkspaceActions`.
@MainActor
final class MCPServer {
    /// Newest first; an `initialize` asking for another version gets the newest.
    static let protocolVersions = ["2025-06-18", "2025-03-26", "2024-11-05"]

    let actions: WorkspaceActions
    var permissions: MCPPermissions
    let tools: [MCPTool]

    init(actions: WorkspaceActions, permissions: MCPPermissions = [], tools: [MCPTool] = MCPTool.all) {
        self.actions = actions
        self.permissions = permissions
        self.tools = tools
    }

    enum ErrorCode: Int {
        case parseError = -32700
        case invalidRequest = -32600
        case methodNotFound = -32601
        case invalidParams = -32602
        case internalError = -32603
    }

    // MARK: Messages

    /// Handles a request body: one message, or (older protocol versions) a batch. `nil` when there's nothing
    /// to answer (only notifications or responses).
    func handle(body: Data) async -> Data? {
        let message: JSONValue
        do {
            message = try JSONValue(parsing: body)
        } catch {
            return Self.error(id: .null, .parseError, "The body isn’t JSON.").data()
        }
        if case let .array(batch) = message {
            guard !batch.isEmpty else { return Self.error(id: .null, .invalidRequest, "The batch is empty.").data() }
            var replies: [JSONValue] = []
            for message in batch {
                if let reply = await handle(message) { replies.append(reply) }
            }
            return replies.isEmpty ? nil : JSONValue.array(replies).data()
        }
        return await handle(message)?.data()
    }

    /// Handles one JSON-RPC message; `nil` for notifications and responses.
    func handle(_ message: JSONValue) async -> JSONValue? {
        guard message["jsonrpc"] == "2.0" else {
            return Self.error(id: message["id"] ?? .null, .invalidRequest, "Only JSON-RPC 2.0 is supported.")
        }
        guard let method = message["method"]?.string else {
            // A response to a server request (this server sends none) or junk: nothing to say.
            return message["id"] == nil || message["result"] != nil || message["error"] != nil
                ? nil : Self.error(id: message["id"] ?? .null, .invalidRequest, "The message has no method.")
        }
        guard let id = message["id"], id != .null else {
            // Notifications (`notifications/initialized`, `notifications/cancelled`…) need no answer.
            return nil
        }
        let params = message["params"]
        do {
            let result: JSONValue = switch method {
            case "initialize": initialize(params)
            case "ping": [:]
            case "tools/list": ["tools": .array(visibleTools.map(\.listing))]
            case "tools/call": try await callTool(params)
            default: throw RPCError(code: .methodNotFound, message: "There’s no method “\(method)”.")
            }
            return ["jsonrpc": "2.0", "id": id, "result": result]
        } catch let error as RPCError {
            return Self.error(id: id, error.code, error.message)
        } catch {
            return Self.error(id: id, .internalError, error.localizedDescription)
        }
    }

    private struct RPCError: Error {
        var code: ErrorCode
        var message: String
    }

    static func error(id: JSONValue, _ code: ErrorCode, _ message: String) -> JSONValue {
        ["jsonrpc": "2.0", "id": id, "error": ["code": .int(code.rawValue), "message": .string(message)]]
    }

    // MARK: Lifecycle

    private func initialize(_ params: JSONValue?) -> JSONValue {
        let requested = params?["protocolVersion"]?.string
        let version = requested.flatMap { Self.protocolVersions.contains($0) ? $0 : nil } ?? Self.protocolVersions[0]
        let bundle = Bundle.main
        let name = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
            ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "BrickWorkspace"
        let appVersion = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        return [
            "protocolVersion": .string(version),
            "capabilities": ["tools": ["listChanged": false]],
            "serverInfo": ["name": .string(name), "title": .string(name), "version": .string(appVersion)],
            "instructions": .string("""
            Works with the user's LEGO inventories in \(name) and the BrickLink catalog. Inventories are lists of lots \
            (an item in a color and condition, with a quantity and price); find them with list_inventories and read them \
            with read_lots. Every change is one step the user can undo in the app. Prices in price guides are US dollars; \
            lot prices are in the inventory's currency.
            """),
        ]
    }

    // MARK: Tools

    /// The tools the permissions allow.
    var visibleTools: [MCPTool] { tools.filter { permissions.contains($0.permission) } }

    private func callTool(_ params: JSONValue?) async throws -> JSONValue {
        guard let name = params?["name"]?.string else {
            throw RPCError(code: .invalidParams, message: "tools/call needs a tool name.")
        }
        guard let tool = tools.first(where: { $0.name == name }) else {
            throw RPCError(code: .invalidParams, message: "There’s no tool “\(name)”.")
        }
        do {
            guard permissions.contains(tool.permission) else { throw Self.refusal(tool.permission) }
            let arguments = try MCPArguments(params?["arguments"])
            switch try await tool.run(actions, arguments, permissions) {
            case let .value(value):
                var result: JSONValue = ["content": [["type": "text", "text": .string(value.text)]], "isError": false]
                if case .object = value, case var .object(object) = result {
                    object["structuredContent"] = value
                    result = .object(object)
                }
                return result
            case let .image(data, mimeType, caption):
                return [
                    "content": [
                        ["type": "image", "data": .string(data.base64EncodedString()), "mimeType": .string(mimeType)],
                        ["type": "text", "text": .string(caption)],
                    ],
                    "isError": false,
                ]
            }
        } catch {
            // Tool failures go back to the assistant as results, so it can correct itself.
            return ["content": [["type": "text", "text": .string(error.localizedDescription)]], "isError": true]
        }
    }

    /// The error for a tool the user hasn't allowed.
    static func refusal(_ permission: MCPPermissions) -> ActionError {
        .invalidArgument(String(localized: "Not allowed: the user hasn’t let assistants “\(permission.localizedName)”. They can allow it in the app’s Settings > Assistants."))
    }
}
