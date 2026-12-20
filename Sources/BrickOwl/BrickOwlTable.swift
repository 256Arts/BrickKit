import BrickCore
import BrickInventoryTools
import Foundation

/// Brick Owl documents the GET endpoint, not its response fields. Offer scalar columns from
/// actual arrays of records. Never guess the meaning of a column or expose entire records.
public struct BrickOwlTable: Identifiable, Sendable {
    public let id = UUID()
    public let name: String
    public let columns: [String]
    public var count: Int { rows.count }
    private let rows: [[String: String]]

    public struct Mapping: Equatable, Sendable {
        public var boid: String?
        public var quantity: String?
        public var color: String?
        public var condition: String?

        public init() {}

        public var isComplete: Bool {
            let chosen = [boid, quantity, color, condition].compactMap { $0 }
            return boid != nil && quantity != nil && Set(chosen).count == chosen.count
        }
    }

    init(name: String, rows: [[String: String]]) {
        self.name = name
        self.rows = rows
        self.columns = Set(rows.flatMap(\.keys)).sorted()
    }

    static func tables(in data: Data) throws -> [Self] {
        guard let root = try? JSONSerialization.jsonObject(with: data) else { throw BrickOwlClient.Failure.unsupportedResponse }
        if let records = root as? [[String: Any]] {
            return [try table(name: "", records: records)]
        }
        guard let object = root as? [String: Any] else { throw BrickOwlClient.Failure.unsupportedResponse }
        let tables = try object.keys.sorted().compactMap { name -> Self? in
            guard let records = object[name] as? [[String: Any]] else { return nil }
            return try table(name: name, records: records)
        }
        guard !tables.isEmpty else { throw BrickOwlClient.Failure.unsupportedResponse }
        return tables
    }

    private static func table(name: String, records: [[String: Any]]) throws -> Self {
        guard records.count <= 100_000 else { throw BrickOwlClient.Failure.tooLarge }
        var excluded: Set<String> = []
        var rows: [[String: String]] = []
        for record in records {
            try Task.checkCancellation()
            var row: [String: String] = [:]
            for (key, value) in record where !(value is NSNull) {
                let text: String
                if let string = value as? String {
                    text = string
                } else if let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
                    text = number.stringValue
                } else {
                    excluded.insert(key)
                    continue
                }
                // Discard free text (including notes) before returning to the app. A sentinel
                // distinguishes an invalid value from a missing optional color or condition.
                let numeric = text.utf8.count <= 40 && text.utf8.allSatisfy { (48...57).contains($0) || $0 == 45 }
                row[key] = numeric || condition(text).0 != nil ? text : "?"
            }
            rows.append(row)
        }
        if !excluded.isEmpty {
            for index in rows.indices { rows[index] = rows[index].filter { !excluded.contains($0.key) } }
        }
        let result = Self(name: name, rows: rows)
        guard rows.isEmpty || result.columns.count >= 2 else { throw BrickOwlClient.Failure.unsupportedResponse }
        return result
    }

    /// The only condition codes interpreted are those documented for Collection > Update Lot.
    private static func condition(_ code: String?) -> (BrickLink.Condition?, BrickLink.SubCondition) {
        switch code {
        case "new": (.new, .none)
        case "news": (.new, .sealed)
        case "newc": (.new, .complete)
        case "newi": (.new, .incomplete)
        case "usedc": (.used, .complete)
        case "usedi": (.used, .incomplete)
        case "usedn", "usedg", "useda": (.used, .none)
        default: (nil, .none)
        }
    }

    @concurrent public func preview(_ mapping: Mapping, catalog: BrickLink.Catalog?) async throws -> BrickOwlPreview {
        guard mapping.isComplete, let boid = mapping.boid, let quantity = mapping.quantity,
              [boid, quantity, mapping.color, mapping.condition].compactMap({ $0 }).allSatisfy(columns.contains)
        else { throw BrickOwlClient.Failure.invalidMapping }

        var result = BrickLink.CollectionImport(title: "Brick Owl")
        for (index, row) in rows.enumerated() {
            try Task.checkCancellation()
            let fields = (row[boid] ?? "").split(separator: "-", omittingEmptySubsequences: false)
            let color = mapping.color.flatMap { row[$0] } ?? ""
            guard (1...2).contains(fields.count), fields.allSatisfy({ UInt64($0) != nil }),
                  let value = row[quantity], let count = Int32(value), count > 0,
                  color.isEmpty || UInt32(color) != nil else { throw BrickOwlClient.Failure.invalidRow(index + 1) }
            let base = String(fields[0])
            let suffix = fields.count == 2 ? String(fields[1]) : nil
            let explicit = color.isEmpty ? nil : color
            var lot = BrickLink.Lot(reference: Self.reference(base: base, suffix: suffix, explicit: explicit, catalog: catalog))
            lot.quantity = Int(count)
            (lot.collectionCondition, lot.subCondition) = Self.condition(mapping.condition.flatMap { row[$0] })
            result.append(lot)
        }
        return BrickOwlPreview(lots: result.lists.flatMap(\.lots), possibleDuplicates: result.possibleDuplicates())
    }

    private static func reference(base: String, suffix: String?, explicit: String?, catalog: BrickLink.Catalog?) -> BrickLink.Reference {
        let color = explicit ?? suffix
        let source = base + (suffix.map { "-" + $0 } ?? "")
        var raw = BrickLink.RawReference(itemTypeID: nil, itemID: "BOID:\(source)")
        if let color { raw.colorName = "Brick Owl \(color)" }
        guard let catalog, suffix == nil || explicit == nil || suffix == explicit,
              let id = BrickLink.RebrickableMapping.brickOwlItem(base, colorID: color.flatMap(Int.init)),
              let item = catalog.item(typeID: id.typeID, id: id.id) else { return .unresolved(raw) }
        if item.itemType?.hasColors == true {
            guard let color, let number = Int(color), let mapped = BrickLink.RebrickableMapping.brickOwlColorID(number),
                  mapped != 0, let match = catalog.color(id: mapped) else { return .unresolved(raw) }
            return .resolved(item, .color(match))
        }
        guard color == nil, let none = catalog.color(id: 0) else { return .unresolved(raw) }
        return .resolved(item, .color(none))
    }
}

public struct BrickOwlPreview: Sendable {
    public let lots: [BrickLink.Lot]
    public let possibleDuplicates: Int

    /// A fresh, unrelated local inventory. No remote lot IDs, seller fields, or link for write-back.
    public func localCopy(selected: Set<UUID>, currencyCode: String) throws -> BrickLink.Inventory {
        let copied = lots.filter { selected.contains($0.id) }.map { $0.duplicated() }
        guard !copied.isEmpty, copied.count == selected.count else { throw BrickOwlClient.Failure.invalidMapping }
        var inventory = BrickLink.Inventory(lots: copied, currencyCode: currencyCode)
        inventory.purpose = .collection
        return inventory
    }
}
