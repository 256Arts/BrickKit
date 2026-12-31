import BrickCore
import BrickInventoryTools
import Foundation

/// Read-only collection snapshot. The live endpoint returns an array with string `boid`
/// and `qty` fields, and short (`con`) and detailed (`full_con`) condition codes.
public struct BrickOwlCollection: Sendable {
    public var count: Int { rows.count }
    private let rows: [Row]

    private struct Row: Sendable, Decodable {
        let item: String
        let color: String?
        let quantity: Int
        let condition: BrickLink.Condition?
        let subCondition: BrickLink.SubCondition

        private enum CodingKeys: String, CodingKey {
            case boid, qty, con, fullCondition = "full_con"
        }

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            let boid = try fields.decode(String.self, forKey: .boid)
            let parts = boid.split(separator: "-", omittingEmptySubsequences: false)
            let qty = try fields.decode(String.self, forKey: .qty)
            guard (1...2).contains(parts.count), parts.allSatisfy({ Self.digits($0) && UInt64($0) != nil }),
                  Self.digits(qty), let count = Int32(qty), count > 0 else {
                throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid item or quantity"))
            }
            item = String(parts[0])
            color = parts.count == 2 ? String(parts[1]) : nil
            quantity = Int(count)
            let code = try fields.decodeIfPresent(String.self, forKey: .fullCondition)
                ?? fields.decodeIfPresent(String.self, forKey: .con)
            (condition, subCondition) = BrickOwlCollection.condition(code)
        }

        private static func digits(_ text: some StringProtocol) -> Bool {
            !text.isEmpty && text.utf8.allSatisfy { (48...57).contains($0) }
        }
    }

    private struct Payload: Decodable {
        let rows: [Row]

        init(from decoder: any Decoder) throws {
            var container = try decoder.unkeyedContainer()
            let limit = 100_000
            guard (container.count ?? 0) <= limit else { throw BrickOwlClient.Failure.tooLarge }
            var rows: [Row] = []
            while !container.isAtEnd {
                try Task.checkCancellation()
                guard rows.count < limit else { throw BrickOwlClient.Failure.tooLarge }
                do { rows.append(try container.decode(Row.self)) }
                catch is DecodingError { throw BrickOwlClient.Failure.invalidRow(rows.count + 1) }
            }
            self.rows = rows
        }
    }

    static func decode(_ data: Data) throws -> Self {
        do { return Self(rows: try JSONDecoder().decode(Payload.self, from: data).rows) }
        catch is DecodingError { throw BrickOwlClient.Failure.unsupportedResponse }
    }

    private static func condition(_ code: String?) -> (BrickLink.Condition?, BrickLink.SubCondition) {
        switch code {
        case "new": (.new, .none)
        case "news": (.new, .sealed)
        case "newc": (.new, .complete)
        case "newi": (.new, .incomplete)
        case "usedc": (.used, .complete)
        case "usedi": (.used, .incomplete)
        case "used", "usedn", "usedg", "useda": (.used, .none)
        default: (nil, .none)
        }
    }

    @concurrent public func preview(catalog: BrickLink.Catalog?) async throws -> BrickOwlPreview {
        var result = BrickLink.CollectionImport(title: "Brick Owl")
        for row in rows {
            try Task.checkCancellation()
            var lot = BrickLink.Lot(reference: Self.reference(base: row.item, color: row.color, catalog: catalog))
            lot.quantity = row.quantity
            (lot.collectionCondition, lot.subCondition) = (row.condition, row.subCondition)
            result.append(lot)
        }
        return BrickOwlPreview(lots: result.lists.flatMap(\.lots), possibleDuplicates: result.possibleDuplicates())
    }

    private static func reference(base: String, color: String?, catalog: BrickLink.Catalog?) -> BrickLink.Reference {
        let source = base + (color.map { "-" + $0 } ?? "")
        var raw = BrickLink.RawReference(itemTypeID: nil, itemID: "BOID:\(source)")
        if let color { raw.colorName = "Brick Owl \(color)" }
        guard let catalog,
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
        guard !copied.isEmpty, copied.count == selected.count else { throw BrickOwlClient.Failure.invalidSelection }
        var inventory = BrickLink.Inventory(lots: copied, currencyCode: currencyCode)
        inventory.purpose = .collection
        return inventory
    }
}
