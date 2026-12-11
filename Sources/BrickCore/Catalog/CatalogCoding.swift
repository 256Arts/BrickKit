import Foundation

// Codable support for catalog values. Items and colors are handles into a `Catalog`, so they encode as their
// BrickLink ids and decode only when the decoder's `userInfo[.brickLinkCatalog]` names the catalog to look them up in.

extension CodingUserInfoKey {
    /// The `BrickLink.Catalog` that decoded items, colors and lot references resolve against.
    public static let brickLinkCatalog = CodingUserInfoKey(rawValue: "BrickLink.Catalog")!
}

extension Decoder {
    /// The catalog set under `CodingUserInfoKey.brickLinkCatalog`, if any.
    public var brickLinkCatalog: BrickLink.Catalog? { userInfo[.brickLinkCatalog] as? BrickLink.Catalog }

    /// The catalog to resolve against; throws when the decoder has none.
    public func requireBrickLinkCatalog(for what: String) throws -> BrickLink.Catalog {
        guard let catalog = brickLinkCatalog else {
            throw DecodingError.dataCorrupted(.init(codingPath: codingPath,
                                                    debugDescription: "Decoding \(what) needs userInfo[.brickLinkCatalog]."))
        }
        return catalog
    }
}

extension BrickLink.Condition: Codable {
    public init(from decoder: any Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        switch text.lowercased() {
        case "new", "n": self = .new
        case "used", "u": self = .used
        case "any", "x": self = .any
        default: throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Unknown condition “\(text)”."))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .new: try container.encode("new")
        case .used: try container.encode("used")
        case .any: try container.encode("any")
        }
    }
}

extension BrickLink.RGBA: Codable {
    /// Lowercase `#rrggbb`; `#aarrggbb` when `includingAlpha` and the color isn't opaque.
    public func hexString(includingAlpha: Bool = false) -> String {
        let channels = includingAlpha && alpha != 255 ? [alpha, red, green, blue] : [red, green, blue]
        return "#" + channels.map { String(format: "%02x", $0) }.joined()
    }

    /// `#rgb`, `#rrggbb` or `#aarrggbb` (the `#` is optional).
    public init?(hexString: String) {
        var digits = Substring(hexString.trimmingCharacters(in: .whitespaces))
        if digits.first == "#" { digits.removeFirst() }
        guard [3, 6, 8].contains(digits.count), digits.allSatisfy(\.isHexDigit), let value = UInt32(digits, radix: 16) else { return nil }
        func byte(_ shift: UInt32) -> UInt8 { UInt8(truncatingIfNeeded: value >> shift) }
        if digits.count == 3 {
            func nibble(_ shift: UInt32) -> UInt8 { UInt8(truncatingIfNeeded: value >> shift & 0xF) * 17 }
            self.init(red: nibble(8), green: nibble(4), blue: nibble(0))
        } else {
            self.init(red: byte(16), green: byte(8), blue: byte(0), alpha: digits.count == 8 ? byte(24) : 255)
        }
    }

    public init(from decoder: any Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let color = Self(hexString: text) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "“\(text)” isn’t a #rrggbb or #aarrggbb color."))
        }
        self = color
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(hexString(includingAlpha: true))
    }
}

extension BrickLink.Item: Codable {
    private enum CodingKeys: String, CodingKey { case type, id }

    /// `{"type": "P", "id": "3001"}`; decoding follows the catalog's changelog for renumbered items.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        let id = try container.decode(String.self, forKey: .id)
        let catalog = try decoder.requireBrickLinkCatalog(for: "an item")
        guard let typeID = type.first, type.count == 1,
              let item = catalog.resolution(of: .init(itemTypeID: typeID, itemID: id)).item else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "No catalog item \(type) \(id)."))
        }
        self = item
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(itemTypeID.map(String.init) ?? "", forKey: .type)
        try container.encode(id, forKey: .id)
    }
}

extension BrickLink.ColorChoice: Codable {
    /// Decodes a BrickLink color id, or `nil` for the string `"any"`, without looking the id up.
    public static func decodeID(from decoder: any Decoder) throws -> UInt32? {
        let container = try decoder.singleValueContainer()
        guard let text = try? container.decode(String.self) else { return try container.decode(UInt32.self) }
        guard text.lowercased() == "any" else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "A color is an id or \"any\"."))
        }
        return nil
    }

    /// A BrickLink color id, or the string `"any"`.
    public init(from decoder: any Decoder) throws {
        guard let id = try Self.decodeID(from: decoder) else { self = .any; return }
        guard let color = try decoder.requireBrickLinkCatalog(for: "a color").color(id: id) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "No catalog color \(id)."))
        }
        self = .color(color)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .any: try container.encode("any")
        case let .color(color): try container.encode(color.id)
        }
    }
}
