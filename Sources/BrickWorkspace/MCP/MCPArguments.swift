import Foundation

/// A tool call's `arguments`, read with errors an assistant can act on.
struct MCPArguments {
    let values: [String: JSONValue]

    init(_ value: JSONValue?) throws {
        switch value {
        case nil, .null?: values = [:]
        case let .object(object)?: values = object
        default: throw ActionError.invalidArgument("Arguments must be an object.")
        }
    }

    init(object: [String: JSONValue]) {
        values = object
    }

    private func value(_ key: String) -> JSONValue? {
        guard let value = values[key], value != .null else { return nil }
        return value
    }

    private func invalid(_ key: String, _ expected: String) -> ActionError {
        .invalidArgument("“\(key)” must be \(expected).")
    }

    func string(_ key: String) throws -> String? {
        guard let value = value(key) else { return nil }
        guard let string = value.string else { throw invalid(key, "a string") }
        return string
    }

    func requiredString(_ key: String) throws -> String {
        guard let string = try string(key), !string.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw ActionError.invalidArgument("“\(key)” is required.")
        }
        return string
    }

    func int(_ key: String, in range: ClosedRange<Int>? = nil) throws -> Int? {
        guard let value = value(key) else { return nil }
        guard let int = value.int else { throw invalid(key, "a whole number") }
        if let range, !range.contains(int) { throw invalid(key, "between \(range.lowerBound) and \(range.upperBound)") }
        return int
    }

    func double(_ key: String) throws -> Double? {
        guard let value = value(key) else { return nil }
        guard let double = value.double, double.isFinite else { throw invalid(key, "a number") }
        return double
    }

    func bool(_ key: String) throws -> Bool? {
        guard let value = value(key) else { return nil }
        guard let bool = value.bool else { throw invalid(key, "true or false") }
        return bool
    }

    func ints(_ key: String) throws -> [Int]? {
        guard let value = value(key) else { return nil }
        guard let array = value.array else { throw invalid(key, "an array of whole numbers") }
        return try array.map { element in
            guard let int = element.int else { throw invalid(key, "an array of whole numbers") }
            return int
        }
    }

    func strings(_ key: String) throws -> [String]? {
        guard let value = value(key) else { return nil }
        guard let array = value.array else { throw invalid(key, "an array of strings") }
        return try array.map { element in
            guard let string = element.string else { throw invalid(key, "an array of strings") }
            return string
        }
    }

    func objects(_ key: String) throws -> [MCPArguments]? {
        guard let value = value(key) else { return nil }
        guard let array = value.array else { throw invalid(key, "an array of objects") }
        return try array.map { element in
            guard let object = element.object else { throw invalid(key, "an array of objects") }
            return MCPArguments(object: object)
        }
    }

    func object(_ key: String) throws -> MCPArguments? {
        guard let value = value(key) else { return nil }
        guard let object = value.object else { throw invalid(key, "an object") }
        return MCPArguments(object: object)
    }

    /// One of `choices`' keys.
    func choice<T>(_ key: String, _ choices: KeyValuePairs<String, T>) throws -> T? {
        guard let text = try string(key) else { return nil }
        guard let match = choices.first(where: { $0.key.caseInsensitiveCompare(text) == .orderedSame }) else {
            throw invalid(key, "one of " + choices.map { "“\($0.key)”" }.joined(separator: ", "))
        }
        return match.value
    }

    /// A color: a BrickLink color id or a name.
    func color(_ key: String = "color") throws -> ColorReference? {
        switch value(key) {
        case nil: return nil
        case let .string(text)?: return UInt32(text.trimmingCharacters(in: .whitespaces)).map(ColorReference.id) ?? .name(text)
        case let value?:
            guard let id = value.int, let id = UInt32(exactly: id) else { throw invalid(key, "a color id or name") }
            return .id(id)
        }
    }

    /// `item` (an id, or a type letter and id like `P3001`) and an optional `item_type`.
    func item() throws -> ItemReference {
        let id = try requiredString("item").trimmingCharacters(in: .whitespaces)
        if let type = try string("item_type") { return ItemReference(id: id, itemType: type) }
        return ItemReference(id: id)
    }

    /// An absolute file path (`~` allowed).
    func fileURL(_ key: String) throws -> URL? {
        guard let path = try string(key) else { return nil }
        let expanded = (path as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else { throw invalid(key, "an absolute path") }
        return URL(filePath: expanded)
    }

    // MARK: Lots

    static let conditions: KeyValuePairs<String, BrickLink.Condition> = ["new": .new, "used": .used]
    static let completeness: KeyValuePairs<String, BrickLink.SubCondition> = [
        "none": .none, "complete": .complete, "incomplete": .incomplete, "sealed": .sealed,
    ]
    static let statuses: KeyValuePairs<String, BrickLink.Status> = ["include": .include, "exclude": .exclude, "extra": .extra]
    static let stockrooms: KeyValuePairs<String, BrickLink.Stockroom> = ["none": .none, "a": .a, "b": .b, "c": .c]

    /// Number fields `adjust` can change, by argument name.
    static let adjustableFields: KeyValuePairs<String, BrickLink.LotField> = [
        "quantity": .quantity, "have": .have, "price": .price, "cost": .cost, "sale": .sale, "bulk": .bulk,
        "tier1_quantity": .tierQ1, "tier1_price": .tierP1, "tier2_quantity": .tierQ2, "tier2_price": .tierP2,
        "tier3_quantity": .tierQ3, "tier3_price": .tierP3, "weight": .weight,
    ]

    /// Lot values (`color`, `condition`, `quantity`, `price`, …), plus `adjust` entries.
    func lotChanges(includingItem: Bool) throws -> LotChanges {
        var changes = LotChanges(
            color: try color(), condition: try choice("condition", Self.conditions),
            completeness: try choice("completeness", Self.completeness), status: try choice("status", Self.statuses),
            quantity: try int("quantity", in: -9_999_999 ... 9_999_999), have: try int("have", in: 0 ... 9_999_999),
            price: try double("price"), cost: try double("cost"), sale: try int("sale", in: 0 ... 99),
            bulk: try int("bulk", in: 1 ... 9_999_999), remarks: try string("remarks"), comments: try string("comments"),
            reserved: try string("reserved"), retain: try bool("retain"), stockroom: try choice("stockroom", Self.stockrooms))
        if includingItem, values["item"] != nil { changes.item = try item() }
        for adjustment in try objects("adjust") ?? [] {
            guard let field = try adjustment.choice("field", Self.adjustableFields) else {
                throw ActionError.invalidArgument("Each adjustment needs a “field”.")
            }
            let change = try adjustment.requiredString("change")
            guard let operation = BrickLink.NumericOperation(entry: change, locale: Locale(identifier: "en_US_POSIX")) else {
                throw ActionError.invalidArgument("“\(change)” isn’t a change. Use a value (“12”), a difference (“+5”, “-0.5”), a percentage (“+10%”) or a factor (“*2”, “/2”).")
            }
            changes.adjustments.append(.init(field: field, operation: operation))
        }
        return changes
    }
}
