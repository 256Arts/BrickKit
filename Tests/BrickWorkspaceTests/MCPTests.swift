import Foundation
import Testing
@testable import BrickWorkspace

@MainActor @Suite struct MCPServerTests {
    func request(_ method: String, id: Int = 1, params: JSONValue? = nil) -> JSONValue {
        var message: [String: JSONValue] = ["jsonrpc": "2.0", "id": .int(id), "method": .string(method)]
        if let params { message["params"] = params }
        return .object(message)
    }

    func call(_ server: MCPServer, _ tool: String, _ arguments: JSONValue = [:]) async throws -> JSONValue {
        let reply = await server.handle(request("tools/call", params: ["name": .string(tool), "arguments": arguments]))
        return try #require(reply?["result"])
    }

    @Test func lifecycle() async throws {
        let folder = try TemporaryFolder()
        let server = MCPServer(actions: try makeActionsWorkspace(folder).actions)

        let reply = try #require(await server.handle(request("initialize", params: [
            "protocolVersion": "2025-06-18", "capabilities": [:], "clientInfo": ["name": "test", "version": "1"],
        ])))
        #expect(reply["id"] == 1)
        #expect(reply["result"]?["protocolVersion"] == "2025-06-18")
        #expect(reply["result"]?["capabilities"]?["tools"] != nil)
        #expect(reply["result"]?["serverInfo"]?["name"]?.string != nil)

        let future = await server.handle(request("initialize", params: ["protocolVersion": "2099-01-01"]))
        #expect(future?["result"]?["protocolVersion"] == .string(MCPServer.protocolVersions[0]))

        #expect(await server.handle(["jsonrpc": "2.0", "method": "notifications/initialized"]) == nil)
        #expect(await server.handle(body: Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)) == nil)
        #expect(await server.handle(request("ping", id: 7)) == ["jsonrpc": "2.0", "id": 7, "result": [:]])
    }

    @Test func protocolErrors() async throws {
        let folder = try TemporaryFolder()
        let server = MCPServer(actions: try makeActionsWorkspace(folder).actions)

        let parse = try JSONValue(parsing: try #require(await server.handle(body: Data("{oops".utf8))))
        #expect(parse["error"]?["code"] == .int(-32700))
        #expect(parse["id"] == .null)
        #expect(await server.handle(request("nope"))?["error"]?["code"] == .int(-32601))
        #expect(await server.handle(["jsonrpc": "1.0", "id": 1, "method": "ping"])?["error"]?["code"] == .int(-32600))
        #expect(await server.handle(request("tools/call", params: ["name": "nope"]))?["error"]?["code"] == .int(-32602))

        // Batches (older protocol versions) answer every request in one array.
        let batch = Data(#"[{"jsonrpc":"2.0","id":1,"method":"ping"},{"jsonrpc":"2.0","method":"notifications/initialized"},{"jsonrpc":"2.0","id":"b","method":"ping"}]"#.utf8)
        let replies = try JSONValue(parsing: try #require(await server.handle(body: batch)))
        #expect(replies.array?.map { $0["id"] } == [1, "b"])
    }

    @Test func permissionsHideAndRefuseTools() async throws {
        let folder = try TemporaryFolder()
        let server = MCPServer(actions: try makeActionsWorkspace(folder).actions)

        func listed() async -> [String] {
            await server.handle(request("tools/list"))?["result"]?["tools"]?.array?.compactMap { $0["name"]?.string } ?? []
        }
        #expect(await listed().isEmpty)
        server.permissions = .catalogRead
        #expect(Set(await listed()) == ["search_catalog", "get_catalog_items", "get_catalog_schema", "get_item_picture", "get_price_guides"])
        server.permissions = [.documentRead, .documentOpen]
        #expect(await listed().contains("read_lots"))
        #expect(await !listed().contains("add_lots"))
        server.permissions = .all
        #expect(await listed().count == MCPTool.all.count)
        #expect(Set(MCPTool.all.map(\.name)).count == MCPTool.all.count)

        // Every listing has a title, description and object input schema.
        for tool in MCPTool.all {
            #expect(tool.listing["inputSchema"]?["type"] == "object", "\(tool.name)")
            #expect(!tool.description.isEmpty)
        }

        server.permissions = .documentRead
        let refused = try await call(server, "create_inventory", ["name": "Sneaky"])
        #expect(refused["isError"] == true)
        #expect(await server.actions.listInventories().isEmpty)

        // Adding parts to an existing inventory needs permission to edit too.
        server.permissions = [.documentOpen]
        let partOut = try await call(server, "part_out_item", ["item": "6020-1", "inventory": "Parts"])
        #expect(partOut["isError"] == true)
        #expect(partOut["content"]?.array?.first?["text"]?.string?.contains("Edit lots") == true)
    }

    @Test func inventoryTools() async throws {
        let folder = try TemporaryFolder()
        let workspace = try makeActionsWorkspace(folder)
        let server = MCPServer(actions: workspace.actions, permissions: .all)

        let created = try await call(server, "create_inventory", ["name": "Parts", "currency": "EUR"])
        #expect(created["isError"] == false)
        #expect(created["structuredContent"]?["id"] == "library:Parts.bsx")
        workspace.openDocument(for: .library("Parts.bsx"))?.undoManager.groupsByEvent = false

        let added = try await call(server, "add_lots", [
            "inventory": "Parts",
            "lots": [["item": "P3001", "color": "Red", "quantity": 10, "price": 0.2], ["item": "3003", "condition": "used"]],
        ])
        #expect(added["isError"] == false, "\(added)")
        #expect(added["structuredContent"]?["changed_lots"] == 2)
        #expect(added["structuredContent"]?["undo_name"] == "Add Lots")

        let edited = try await call(server, "edit_lots", [
            "inventory": "library:Parts.bsx", "indexes": [0],
            "set": ["remarks": "B2"], "adjust": [["field": "price", "change": "+50%"]],
        ])
        #expect(edited["isError"] == false, "\(edited)")
        #expect(abs((edited["structuredContent"]?["lots"]?.array?.first?["price"]?.double ?? 0) - 0.3) < 1e-9)

        let read = try await call(server, "read_lots", ["inventory": "Parts", "limit": 1])
        let page = try #require(read["structuredContent"])
        #expect(page["matching_lots"] == 2)
        #expect(page["next_offset"] == 1)
        #expect(page["lots"]?.array?.first?["remarks"] == "B2")
        #expect(page["inventory"]?["currency_code"] == "EUR")
        // The text content carries the same JSON for clients without structured content.
        let text = try #require(read["content"]?.array?.first?["text"]?.string)
        #expect(try JSONValue(parsing: Data(text.utf8)) == page)

        let bad = try await call(server, "edit_lots", ["inventory": "Parts", "indexes": [0], "adjust": [["field": "price", "change": "lots"]]])
        #expect(bad["isError"] == true)
        let missing = try await call(server, "read_lots", ["inventory": "Elsewhere"])
        #expect(missing["isError"] == true)
        #expect(missing["content"]?.array?.first?["text"]?.string == "There’s no inventory “Elsewhere”.")

        let removed = try await call(server, "remove_lots", ["inventory": "Parts", "indexes": [1]])
        #expect(removed["structuredContent"]?["inventory"]?["lots"] == 1)
        let undone = try await call(server, "undo", ["inventory": "Parts"])
        #expect(undone["structuredContent"]?["undone"] == "Delete Lot")

        let path = folder.url.appending(path: "Parts.xml").path(percentEncoded: false)
        let exported = try await call(server, "export_bricklink_xml", ["inventory": "Parts", "path": .string(path)])
        #expect(exported["structuredContent"]?["lots"] == 2)
        #expect(FileManager.default.fileExists(atPath: path))

        let shown = try await call(server, "show_inventory", ["inventory": "Parts"])
        #expect(shown["isError"] == false)
        #expect(workspace.requestedInventory == .library("Parts.bsx"))

        let listed = try await call(server, "list_inventories")
        #expect(listed["structuredContent"]?["inventories"]?.array?.count == 1)
    }

    @Test func catalogAndImportTools() async throws {
        let folder = try TemporaryFolder()
        let server = MCPServer(actions: try makeActionsWorkspace(folder).actions, permissions: .all)

        let search = try await call(server, "search_catalog", ["text": "brick", "item_type": "P", "limit": 5])
        #expect(search["structuredContent"]?["items"]?.array?.compactMap { $0["item_type_and_id"]?.string } == ["P3001", "P3003"])
        let schema = try await call(server, "get_catalog_schema", ["include": ["colors"]])
        #expect(schema["structuredContent"]?["colors"]?.array?.count == 3)
        #expect(schema["structuredContent"]?["categories"] == nil)
        let items = try await call(server, "get_catalog_items", ["items": ["S6020-1"]])
        #expect(items["structuredContent"]?["items"]?.array?.first?["has_part_inventory"] == true)

        let imported = try await call(server, "import_inventory", [
            "name": "From XML",
            "content": "<INVENTORY><ITEM><ITEMTYPE>P</ITEMTYPE><ITEMID>3001</ITEMID><COLOR>11</COLOR><QTY>2</QTY></ITEM></INVENTORY>",
        ])
        #expect(imported["structuredContent"]?["lots"] == 1, "\(imported)")

        let parted = try await call(server, "part_out_item", ["item": "6020-1", "extra_parts": "leave_out"])
        #expect(parted["structuredContent"]?["title"] == "6020-1 Magic Shop")
    }
}

@MainActor @Suite struct MCPEndpointTests {
    func endpoint() throws -> (MCPEndpoint, TemporaryFolder) {
        let folder = try TemporaryFolder()
        return (MCPEndpoint(server: MCPServer(actions: try makeActionsWorkspace(folder).actions, permissions: .all)), folder)
    }

    func post(_ body: String, headers: [String: String] = [:]) -> HTTPRequest {
        var all = ["host": "127.0.0.1:45111", "content-type": "application/json", "accept": "application/json, text/event-stream"]
        all.merge(headers) { _, new in new }
        return HTTPRequest(method: "POST", path: "/mcp", headers: all, body: Data(body.utf8))
    }

    @Test func answersJSONAndRefusesRebinding() async throws {
        let (endpoint, _folder) = try endpoint()
        _ = _folder
        let ping = #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#

        let ok = await endpoint.respond(to: post(ping, headers: ["origin": "http://localhost:6274", "mcp-protocol-version": "2025-06-18"]))
        #expect(ok.status == 200)
        #expect(ok.headers.contains { $0 == ("Content-Type", "application/json") })
        #expect(try JSONValue(parsing: ok.body)["result"] == [:])

        #expect(await endpoint.respond(to: post(ping, headers: ["host": "evil.example:45111"])).status == 403)
        #expect(await endpoint.respond(to: post(ping, headers: ["origin": "https://evil.example"])).status == 403)
        #expect(await endpoint.respond(to: post(ping, headers: ["origin": "null"])).status == 403)
        #expect(await endpoint.respond(to: post(ping, headers: ["mcp-protocol-version": "1999-01-01"])).status == 400)
        #expect(await endpoint.respond(to: post(ping, headers: ["content-type": "text/plain"])).status == 415)
        #expect(await endpoint.respond(to: post(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)).status == 202)

        var get = post("")
        get.method = "GET"
        #expect(await endpoint.respond(to: get).status == 405)
        var elsewhere = post(ping)
        elsewhere.path = "/"
        #expect(await endpoint.respond(to: elsewhere).status == 404)
    }

    @Test func loopbackNames() {
        for host in ["localhost", "localhost:45111", "127.0.0.1", "127.0.0.1:1", "[::1]", "[::1]:45111", "LOCALHOST"] {
            #expect(MCPEndpoint.isLoopback(host: host), "\(host)")
        }
        for host in ["", "evil.example", "localhost.evil.example", "127.0.0.2", "192.168.1.2:45111"] {
            #expect(!MCPEndpoint.isLoopback(host: host), "\(host)")
        }
        #expect(!MCPEndpoint.isLoopback(host: nil))
        #expect(MCPEndpoint.isLoopback(origin: "http://127.0.0.1:3000"))
        #expect(MCPEndpoint.isLoopback(origin: "http://[::1]:3000"))
        #expect(!MCPEndpoint.isLoopback(origin: "file://"))
        #expect(!MCPEndpoint.isLoopback(origin: "http://localhost.evil.example"))
    }

    @Test func parsesRequestHeads() throws {
        #expect(try HTTPRequest.parseHead(Data("POST /mcp HTTP/1.1\r\nHost: x".utf8)) == nil)
        let text = "POST /mcp?x=1 HTTP/1.1\r\nHost: localhost\r\nContent-Length: 4\r\nX-A: 1\r\nX-A: 2\r\n\r\nbody"
        let head = try #require(try HTTPRequest.parseHead(Data(text.utf8)))
        #expect(head.request.method == "POST")
        #expect(head.request.path == "/mcp")
        #expect(head.request[header: "x-a"] == "1, 2")
        #expect(head.contentLength == 4)
        #expect(String(decoding: Data(text.utf8)[head.bodyStart...], as: UTF8.self) == "body")

        func status(_ text: String) -> Int? {
            do { _ = try HTTPRequest.parseHead(Data(text.utf8)); return nil } catch { return error.status }
        }
        #expect(status("nonsense\r\n\r\n") == 400)
        #expect(status("POST /mcp HTTP/1.1\r\nContent-Length: 99999999999\r\n\r\n") == 413)
        #expect(status("POST /mcp HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n") == 411)

        let response = HTTPResponse.json(Data("{}".utf8)).data(keepAlive: true)
        #expect(String(decoding: response, as: UTF8.self).hasPrefix("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\n"))
    }

    @Test func permissionsAreTheAppsRawValues() {
        #expect(MCPPermissions.catalogRead.rawValue == 1)
        #expect(MCPPermissions.documentRead.rawValue == 2)
        #expect(MCPPermissions.documentOpen.rawValue == 4)
        #expect(MCPPermissions.documentEdit.rawValue == 8)
        #expect(MCPPermissions.documentSave.rawValue == 16)
        #expect(MCPPermissions(rawValue: 3) == [.catalogRead, .documentRead])
    }

    /// A real round trip over the loopback interface.
    @Test func serviceAnswersOverLoopback() async throws {
        let folder = try TemporaryFolder()
        let service = MCPService(workspace: try makeActionsWorkspace(folder))
        service.start(port: UInt16.random(in: 50_000 ... 60_000), permissions: .catalogRead)
        defer { service.stop() }
        for await state in Observations({ service.state }) where state != .starting { break }
        #expect(service.state == .running)
        let url = try #require(service.url)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/list"}"#.utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(try JSONValue(parsing: data)["result"]?["tools"]?.array?.count == 5)
        // A second request on the same (kept-alive) connection.
        let (again, _) = try await URLSession.shared.data(for: request)
        #expect(try JSONValue(parsing: again)["id"] == 1)
    }

    @Test func serviceStartsStopped() throws {
        let folder = try TemporaryFolder()
        let service = MCPService(workspace: try makeActionsWorkspace(folder))
        #expect(service.state == .stopped)
        #expect(service.url == nil)
        #expect(MCPService.defaultPort == 45111)
    }
}
