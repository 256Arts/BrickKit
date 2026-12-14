import Foundation

/// What a tool returns: a JSON value (sent as text and as structured content) or a picture.
enum MCPToolOutput {
    case value(JSONValue)
    case image(Data, mimeType: String, caption: String)

    static func encoding(_ value: some Encodable) throws -> MCPToolOutput {
        .value(try JSONValue(encoding: value))
    }
}

/// One MCP tool: its description for `tools/list` and what it does.
struct MCPTool: Sendable {
    let name: String
    let title: String
    let description: String
    let permission: MCPPermissions
    let inputSchema: JSONValue
    /// The tool only reads.
    var readOnly = false
    /// The tool can remove or overwrite something (it can still be undone in the app).
    var destructive = false
    let run: @MainActor @Sendable (WorkspaceActions, MCPArguments, MCPPermissions) async throws -> MCPToolOutput

    var listing: JSONValue {
        [
            "name": .string(name),
            "title": .string(title),
            "description": .string(description),
            "inputSchema": inputSchema,
            "annotations": [
                "title": .string(title),
                "readOnlyHint": .bool(readOnly),
                "destructiveHint": .bool(destructive),
                "idempotentHint": .bool(readOnly),
                "openWorldHint": .bool(false),
            ],
        ]
    }
}

// MARK: - Schemas

private enum Schema {
    static func object(_ properties: KeyValuePairs<String, JSONValue>, required: [String] = []) -> JSONValue {
        [
            "type": "object",
            "properties": .object(Dictionary(properties.map { ($0.key, $0.value) }, uniquingKeysWith: { a, _ in a })),
            "required": .array(required.map(JSONValue.string)),
            "additionalProperties": false,
        ]
    }

    static func string(_ description: String) -> JSONValue {
        ["type": "string", "description": .string(description)]
    }

    static func choice(_ description: String, _ values: [String]) -> JSONValue {
        ["type": "string", "description": .string(description), "enum": .array(values.map(JSONValue.string))]
    }

    static func integer(_ description: String, minimum: Int? = nil, maximum: Int? = nil) -> JSONValue {
        var schema: [String: JSONValue] = ["type": "integer", "description": .string(description)]
        if let minimum { schema["minimum"] = .int(minimum) }
        if let maximum { schema["maximum"] = .int(maximum) }
        return .object(schema)
    }

    static func number(_ description: String) -> JSONValue {
        ["type": "number", "description": .string(description), "minimum": 0]
    }

    static func boolean(_ description: String) -> JSONValue {
        ["type": "boolean", "description": .string(description)]
    }

    static func array(_ description: String, of items: JSONValue, maxItems: Int? = nil) -> JSONValue {
        var schema: [String: JSONValue] = ["type": "array", "description": .string(description), "items": items]
        if let maxItems { schema["maxItems"] = .int(maxItems) }
        return .object(schema)
    }

    static let color: JSONValue = [
        "type": ["integer", "string"],
        "description": "A BrickLink color id (5) or name (\"Red\"). get_catalog_schema lists them.",
    ]
    static let item = string("A BrickLink item id, e.g. \"3001\" or \"75192-1\". A type letter may lead it (\"P3001\", \"S75192-1\").")
    static let itemType = choice("The item type letter, if the id alone is ambiguous: P part, S set, M minifigure, B book, G gear, C catalog, I instructions, O original box.",
                                 ["P", "S", "M", "B", "G", "C", "I", "O"])
    static let inventory = string("The inventory's id from list_inventories (e.g. \"library:Parts.bsx\") or its exact name.")
    static let indexes = array("Lot indexes, as read_lots reports them.", of: ["type": "integer", "minimum": 0], maxItems: 10_000)

    /// Lot values shared by add_lots and edit_lots.
    static let lotValues: KeyValuePairs<String, JSONValue> = [
        "color": color,
        "condition": choice("New or used.", ["new", "used"]),
        "completeness": choice("For sets: complete, incomplete or sealed.", ["none", "complete", "incomplete", "sealed"]),
        "status": choice("include (normal), exclude (kept but left out of totals and uploads) or extra.", ["include", "exclude", "extra"]),
        "quantity": integer("How many items."),
        "have": integer("For builds and purchases: how many are on hand.", minimum: 0),
        "price": number("Unit price, in the inventory's currency."),
        "cost": number("Unit cost, in the inventory's currency."),
        "sale": integer("Sale percentage.", minimum: 0, maximum: 99),
        "bulk": integer("Sold only in multiples of this.", minimum: 1),
        "remarks": string("Remarks (in a store: usually the storage location). Not shown to buyers."),
        "comments": string("Description shown to buyers."),
        "reserved": string("BrickLink username the lot is reserved for."),
        "retain": boolean("Keep the lot in the store when it sells out."),
        "stockroom": choice("The store stockroom, or none.", ["none", "a", "b", "c"]),
    ]

    static let adjust = array(
        "Changes relative to each lot's own value, applied after the values above.",
        of: object([
            "field": choice("The number to change.", ["quantity", "have", "price", "cost", "sale", "bulk", "tier1_quantity", "tier1_price",
                                                      "tier2_quantity", "tier2_price", "tier3_quantity", "tier3_price", "weight"]),
            "change": string("\"+5\", \"-0.5\", \"+10%\", \"-25%\", \"*2\", \"/2\", or a plain value."),
        ], required: ["field", "change"]))
}

private func objectSchema(_ parts: [KeyValuePairs<String, JSONValue>], required: [String]) -> JSONValue {
    var properties: [String: JSONValue] = [:]
    for part in parts {
        for (key, value) in part { properties[key] = value }
    }
    return [
        "type": "object",
        "properties": .object(properties),
        "required": .array(required.map(JSONValue.string)),
        "additionalProperties": false,
    ]
}

// MARK: - Tools

extension MCPTool {
    static let all: [MCPTool] = catalogTools + readTools + openTools + editTools + saveTools

    // MARK: Catalog

    static let catalogTools: [MCPTool] = [
        MCPTool(
            name: "search_catalog", title: "Search Catalog",
            description: """
            Searches the BrickLink catalog. The text matches item ids and the starts of name words; "quoted phrases" \
            match together, -word excludes, a part color code (the element id printed on LEGO packaging) finds its part \
            in its color, and id:, name: and year: (year:1990, year:1990-1995) narrow it down. Exact id matches come first.
            """,
            permission: .catalogRead,
            inputSchema: Schema.object([
                "text": Schema.string("What to search for. May be empty when filtering by type, category, color or year."),
                "item_type": Schema.itemType,
                "category_id": Schema.integer("A category id from get_catalog_schema.", minimum: 0),
                "color": Schema.color,
                "min_year": Schema.integer("Released in or after this year."),
                "max_year": Schema.integer("Released in or before this year."),
                "has_parts": Schema.boolean("Only items whose parts are listed, so they can be parted out."),
                "limit": Schema.integer("Most items to return (default 25).", minimum: 1, maximum: CatalogQuery.maximumLimit),
            ]),
            readOnly: true
        ) { actions, args, _ in
            var query = CatalogQuery(text: try args.string("text") ?? "", itemType: try args.string("item_type"),
                                     color: try args.color(), minYear: try args.int("min_year"), maxYear: try args.int("max_year"),
                                     requiresPartInventory: try args.bool("has_parts") ?? false,
                                     limit: try args.int("limit", in: 1 ... CatalogQuery.maximumLimit) ?? 25)
            if let category = try args.int("category_id", in: 0 ... Int(UInt32.max)) { query.categoryID = UInt32(category) }
            return try .encoding(try await actions.catalogQuery(query))
        },
        MCPTool(
            name: "get_catalog_items", title: "Get Catalog Items",
            description: "Looks up catalog items by type letter and id (\"P3001\", \"S75192-1\", \"Msw0001\"). Unknown ids are left out.",
            permission: .catalogRead,
            inputSchema: Schema.object([
                "items": Schema.array("Type letters followed by item ids.", of: ["type": "string"], maxItems: 500),
            ], required: ["items"]),
            readOnly: true
        ) { actions, args, _ in
            let ids = try args.strings("items") ?? []
            let items = try await actions.catalogItems(ids).map { CatalogItem($0) }
            return try .encoding(["items": items])
        },
        MCPTool(
            name: "get_catalog_schema", title: "Get Catalog Schema",
            description: "Lists the catalog's item types, and on request its categories, colors and item relationships, with the ids other tools take.",
            permission: .catalogRead,
            inputSchema: Schema.object([
                "include": Schema.array("What to list besides item types (default: everything).",
                                        of: ["type": "string", "enum": ["categories", "colors", "relationships"]]),
            ]),
            readOnly: true
        ) { actions, args, _ in
            let include = Set(try args.strings("include") ?? ["categories", "colors", "relationships"])
            return try .encoding(try await actions.catalogSchema(categories: include.contains("categories"), colors: include.contains("colors"),
                                                                 relationships: include.contains("relationships")))
        },
        MCPTool(
            name: "get_item_picture", title: "Get Item Picture",
            description: "Gets BrickLink's picture of a catalog item (PNG), in a color or the item's default color.",
            permission: .catalogRead,
            inputSchema: Schema.object(["item": Schema.item, "item_type": Schema.itemType, "color": Schema.color], required: ["item"]),
            readOnly: true
        ) { actions, args, _ in
            let item = try args.item()
            let data = try await actions.catalogPicture(item, color: try args.color())
            return .image(data, mimeType: "image/png", caption: "Picture of \(item.itemType ?? "")\(item.id)")
        },
        MCPTool(
            name: "get_price_guides", title: "Get Price Guides",
            description: """
            Gets BrickLink price guides in US dollars: the last six months of sales (recent_sales_new/used) and the lots \
            for sale now (current_new/used), each with lots, quantity and lowest/average/quantity-average/highest prices. \
            Items that come in colors need a color. Each entry gets its own result or error.
            """,
            permission: .catalogRead,
            inputSchema: Schema.object([
                "items": Schema.array("The items to price.", of: Schema.object(["item": Schema.item, "item_type": Schema.itemType,
                                                                               "color": Schema.color], required: ["item"]), maxItems: 100),
            ], required: ["items"]),
            readOnly: true
        ) { actions, args, _ in
            let requests = try (try args.objects("items") ?? []).map { entry in
                PriceGuideRequest(item: try entry.item(), color: try entry.color())
            }
            return try .encoding(["results": try await actions.priceGuides(requests)])
        },
    ]

    // MARK: Reading inventories

    static let readTools: [MCPTool] = [
        MCPTool(
            name: "list_inventories", title: "List Inventories",
            description: "Lists the inventories: library files, files opened from elsewhere and BrickLink working copies (store, orders…). Lot counts are included for inventories already open.",
            permission: .documentRead,
            inputSchema: Schema.object([:]),
            readOnly: true
        ) { actions, _, _ in
            let inventories = await actions.listInventories()
            return try .encoding(["inventories": inventories])
        },
        MCPTool(
            name: "read_lots", title: "Read Lots",
            description: """
            Reads an inventory's lots in order, a page at a time. Each lot has an index, which edit_lots and remove_lots \
            take; removing lots renumbers the ones after them. The filter works like the app's search field: words match \
            ids, names, colors, remarks and comments; field:value (color:red, condition:used, remarks:A1), qty>5, \
            "phrases" and -exclusions are supported.
            """,
            permission: .documentRead,
            inputSchema: Schema.object([
                "inventory": Schema.inventory,
                "filter": Schema.string("Only lots matching this search."),
                "offset": Schema.integer("Skip this many matching lots (next_offset of the previous page).", minimum: 0),
                "limit": Schema.integer("Most lots to return (default 100).", minimum: 1, maximum: WorkspaceActions.maximumPageSize),
            ], required: ["inventory"]),
            readOnly: true
        ) { actions, args, _ in
            let id = try await actions.inventoryID(named: try args.requiredString("inventory"))
            return try .encoding(try await actions.lots(in: id, filter: try args.string("filter"), offset: try args.int("offset", in: 0 ... .max) ?? 0,
                                                        limit: try args.int("limit", in: 1 ... WorkspaceActions.maximumPageSize) ?? 100))
        },
    ]

    // MARK: Creating and opening

    static let openTools: [MCPTool] = [
        MCPTool(
            name: "create_inventory", title: "Create Inventory",
            description: "Creates an empty inventory in the library.",
            permission: .documentOpen,
            inputSchema: Schema.object([
                "name": Schema.string("The inventory's name (a file name: no \"/\" or \":\")."),
                "currency": Schema.string("ISO 4217 currency code for prices, e.g. \"USD\". Defaults to the system currency."),
            ], required: ["name"])
        ) { actions, args, _ in
            try .encoding(try await actions.createInventory(named: try args.requiredString("name"), currencyCode: try args.string("currency")))
        },
        MCPTool(
            name: "open_file", title: "Open File",
            description: "Opens an inventory file on this Mac. A .bsx file opens in place; BrickLink XML and CSV/TSV files become new library inventories.",
            permission: .documentOpen,
            inputSchema: Schema.object(["path": Schema.string("The file's absolute path.")], required: ["path"])
        ) { actions, args, _ in
            guard let url = try args.fileURL("path") else { throw ActionError.invalidArgument("“path” is required.") }
            return try .encoding(try await actions.openFile(at: url))
        },
        MCPTool(
            name: "import_inventory", title: "Import Inventory",
            description: "Creates a library inventory from file contents: BrickLink XML (mass upload, store download or wanted list), CSV or TSV with a header row, or .bsx.",
            permission: .documentOpen,
            inputSchema: Schema.object([
                "name": Schema.string("The new inventory's name."),
                "content": Schema.string("The file's text."),
                "format": Schema.choice("The format; detected from the content if left out.", ["bricklink_xml", "csv", "bsx"]),
            ], required: ["name", "content"])
        ) { actions, args, _ in
            let content = try args.requiredString("content")
            let format = try args.choice("format", ["bricklink_xml": BrickLink.InventoryFileFormat.brickLinkXML, "csv": .delimitedText, "bsx": .bsx])
                ?? BrickLink.InventoryFileFormat(text: content)
            return try .encoding(try await actions.importInventory(Data(content.utf8), format: format, named: try args.requiredString("name")))
        },
        MCPTool(
            name: "part_out_item", title: "Part Out Item",
            description: """
            Breaks a set, minifigure or other item with a parts list into its parts. They become a new library inventory, \
            or, with "inventory", are added to that one (combined with lots of the same parts; needs permission to edit lots).
            """,
            permission: .documentOpen,
            inputSchema: Schema.object([
                "item": Schema.item,
                "item_type": Schema.itemType,
                "color": Schema.color,
                "quantity": Schema.integer("How many of the item (default 1).", minimum: 1, maximum: 9_999),
                "condition": Schema.choice("The parts' condition (default new).", ["new", "used"]),
                "extra_parts": Schema.choice("The spare parts packed with the item: include as normal lots, mark as extra (default), or leave out.",
                                             ["include", "extra", "leave_out"]),
                "inventory": Schema.string("Add the parts to this inventory instead (id or name)."),
                "name": Schema.string("The new inventory's name (default: the item's id and name)."),
            ], required: ["item"])
        ) { actions, args, permissions in
            var destination: InventoryID?
            if let inventory = try args.string("inventory") {
                guard permissions.contains(.documentEdit) else { throw MCPServer.refusal(.documentEdit) }
                destination = try await actions.inventoryID(named: inventory)
            }
            let summary = try await actions.importPartInventory(
                try args.item(), color: try args.color(), quantity: try args.int("quantity", in: 1 ... 9_999) ?? 1,
                condition: try args.choice("condition", MCPArguments.conditions) ?? .new,
                extraParts: try args.choice("extra_parts", ["include": BrickLink.Status.include, "extra": .extra, "leave_out": .exclude]) ?? .extra,
                into: destination, named: try args.string("name"))
            return try .encoding(summary)
        },
        MCPTool(
            name: "show_inventory", title: "Show Inventory",
            description: "Shows an inventory in the app's window, so the user can see it.",
            permission: .documentOpen,
            inputSchema: Schema.object(["inventory": Schema.inventory], required: ["inventory"])
        ) { actions, args, _ in
            let id = try await actions.inventoryID(named: try args.requiredString("inventory"))
            try await actions.showInventory(id)
            return try .encoding(actions.summary(id))
        },
    ]

    // MARK: Editing

    static let editTools: [MCPTool] = [
        MCPTool(
            name: "add_lots", title: "Add Lots",
            description: "Adds lots of catalog items to the end of an inventory, as one undoable change. Quantity defaults to 1 and color to the item's default color.",
            permission: .documentEdit,
            inputSchema: Schema.object([
                "inventory": Schema.inventory,
                "lots": Schema.array("The lots to add.", of: objectSchema([["item": Schema.item, "item_type": Schema.itemType], Schema.lotValues],
                                                                         required: ["item"]), maxItems: 10_000),
            ], required: ["inventory", "lots"])
        ) { actions, args, _ in
            let id = try await actions.inventoryID(named: try args.requiredString("inventory"))
            let lots = try (try args.objects("lots") ?? []).map { entry in
                NewLot(item: try entry.item(), values: try entry.lotChanges(includingItem: false))
            }
            guard !lots.isEmpty else { throw ActionError.invalidArgument("“lots” is empty.") }
            return try .encoding(try await actions.addLots(lots, to: id))
        },
        MCPTool(
            name: "edit_lots", title: "Edit Lots",
            description: """
            Changes lots by index (from read_lots), as one undoable change. "set" gives every lot the same values, including \
            a different item or color; "adjust" changes numbers relative to each lot's own value (price "+10%", quantity "-1"). \
            Nothing changes if any lot would end up with an invalid value.
            """,
            permission: .documentEdit,
            inputSchema: Schema.object([
                "inventory": Schema.inventory,
                "indexes": Schema.indexes,
                "set": objectSchema([["item": Schema.item, "item_type": Schema.itemType], Schema.lotValues], required: []),
                "adjust": Schema.adjust,
            ], required: ["inventory", "indexes"]),
            destructive: true
        ) { actions, args, _ in
            let id = try await actions.inventoryID(named: try args.requiredString("inventory"))
            var changes = try (try args.object("set") ?? MCPArguments(object: [:])).lotChanges(includingItem: true)
            changes.adjustments += try MCPArguments(object: ["adjust": args.values["adjust"] ?? .null]).lotChanges(includingItem: false).adjustments
            return try .encoding(try await actions.editLots(at: try args.ints("indexes") ?? [], in: id, changes: changes))
        },
        MCPTool(
            name: "remove_lots", title: "Remove Lots",
            description: "Removes lots by index (from read_lots), as one undoable change. Lots after them move up.",
            permission: .documentEdit,
            inputSchema: Schema.object(["inventory": Schema.inventory, "indexes": Schema.indexes], required: ["inventory", "indexes"]),
            destructive: true
        ) { actions, args, _ in
            let id = try await actions.inventoryID(named: try args.requiredString("inventory"))
            return try .encoding(try await actions.removeLots(at: try args.ints("indexes") ?? [], from: id))
        },
        MCPTool(
            name: "undo", title: "Undo",
            description: "Takes back the last change to an inventory, whoever made it (the same as Edit > Undo in the app).",
            permission: .documentEdit,
            inputSchema: Schema.object(["inventory": Schema.inventory], required: ["inventory"]),
            destructive: true
        ) { actions, args, _ in
            let id = try await actions.inventoryID(named: try args.requiredString("inventory"))
            let undone = try await actions.undo(id)
            return .value(["undone": undone.map(JSONValue.string) ?? .null, "inventory": try JSONValue(encoding: actions.summary(id))])
        },
    ]

    // MARK: Files

    static let saveTools: [MCPTool] = [
        MCPTool(
            name: "save_inventory", title: "Save Inventory",
            description: "Saves an inventory now (changes are also saved automatically), or with \"path\" writes a .bsx copy to that file, replacing it.",
            permission: .documentSave,
            inputSchema: Schema.object([
                "inventory": Schema.inventory,
                "path": Schema.string("An absolute path for a copy, ending in .bsx."),
            ], required: ["inventory"]),
            destructive: true
        ) { actions, args, _ in
            let id = try await actions.inventoryID(named: try args.requiredString("inventory"))
            let url = try await actions.saveInventory(id, to: try args.fileURL("path"))
            return .value(["path": .string(url.path(percentEncoded: false))])
        },
        MCPTool(
            name: "export_bricklink_xml", title: "Export BrickLink XML",
            description: "Writes an inventory as a BrickLink mass upload XML file, replacing the file. Excluded and incomplete lots, and lots of any color or condition, are left out.",
            permission: .documentSave,
            inputSchema: Schema.object([
                "inventory": Schema.inventory,
                "path": Schema.string("An absolute path, ending in .xml."),
            ], required: ["inventory", "path"]),
            destructive: true
        ) { actions, args, _ in
            let id = try await actions.inventoryID(named: try args.requiredString("inventory"))
            guard let url = try args.fileURL("path") else { throw ActionError.invalidArgument("“path” is required.") }
            let export = try await actions.exportBrickLinkXML(id, to: url)
            return .value(["path": .string(url.path(percentEncoded: false)), "lots": .int(export.lots), "skipped_lots": .int(export.skippedLots)])
        },
    ]
}
