import BrickCore
import Foundation

// JSON-friendly Codable for lots and the values edits carry, so App Intents and MCP can decode an
// `InventoryEdit` directly. Lots encode only what differs from a new lot; anything left out decodes to
// the new-lot default. References are written as BrickLink ids (plus names when unresolved) and resolve
// against `userInfo[.brickLinkCatalog]` when the decoder has one.

extension BrickLink.Lot: Codable {
    private enum CodingKeys: String, CodingKey {
        case id, sourceCatalog, itemType, itemID, itemName, itemTypeName, categoryID, categoryName, color, colorName
        case status, condition, subCondition, quantity, have, bulkQuantity, price, tierPrices, sale, cost
        case comments, remarks, retain, stockroom, reserved, lotID, alternate, alternateID, counterPart
        case markerText, markerColor, dateAdded, dateLastSold, customWeight
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) throws -> T { try c.decodeIfPresent(T.self, forKey: key) ?? fallback }

        var raw = BrickLink.RawReference()
        raw.sourceCatalog = try c.decodeIfPresent(String.self, forKey: .sourceCatalog)
        raw.itemTypeID = try c.decodeIfPresent(String.self, forKey: .itemType)?.first
        raw.itemID = try value(.itemID, raw.itemID)
        raw.itemName = try value(.itemName, raw.itemName)
        raw.itemTypeName = try value(.itemTypeName, raw.itemTypeName)
        raw.categoryID = try value(.categoryID, raw.categoryID)
        raw.categoryName = try value(.categoryName, raw.categoryName)
        raw.colorName = try value(.colorName, raw.colorName)
        var anyColor = false
        if c.contains(.color) {
            if let id = try BrickLink.ColorChoice.decodeID(from: c.superDecoder(forKey: .color)) { raw.colorID = id } else { anyColor = true }
        }
        let reference = decoder.brickLinkCatalog.map { $0.resolve(raw, allowsAnyColor: anyColor) } ?? .unresolved(raw)

        self.init(id: try value(.id, UUID()), reference: reference)
        status = try value(.status, status)
        condition = try value(.condition, condition)
        subCondition = try value(.subCondition, subCondition)
        quantity = try value(.quantity, quantity)
        have = try value(.have, have)
        bulkQuantity = try value(.bulkQuantity, bulkQuantity)
        price = try value(.price, price)
        let tiers = try value(.tierPrices, [BrickLink.TierPrice]())
        for (i, tier) in tiers.prefix(BrickLink.TierPrices.count).enumerated() { tierPrices[i] = tier }
        sale = try value(.sale, sale)
        cost = try value(.cost, cost)
        comments = try value(.comments, comments)
        remarks = try value(.remarks, remarks)
        retain = try value(.retain, retain)
        stockroom = try value(.stockroom, stockroom)
        reserved = try value(.reserved, reserved)
        lotID = try value(.lotID, lotID)
        alternate = try value(.alternate, alternate)
        alternateID = try value(.alternateID, alternateID)
        counterPart = try value(.counterPart, counterPart)
        markerText = try value(.markerText, markerText)
        markerColor = try c.decodeIfPresent(BrickLink.RGBA.self, forKey: .markerColor)
        dateAdded = try c.decodeIfPresent(Date.self, forKey: .dateAdded)
        dateLastSold = try c.decodeIfPresent(Date.self, forKey: .dateLastSold)
        customWeight = try value(.customWeight, customWeight)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        let blank = BrickLink.Lot(), none = BrickLink.RawReference()
        func put<T: Encodable & Equatable>(_ value: T, _ empty: T, _ key: CodingKeys) throws {
            if value != empty { try c.encode(value, forKey: key) }
        }
        try c.encode(id, forKey: .id)
        let raw = reference.raw
        try c.encodeIfPresent(raw.itemTypeID.map(String.init), forKey: .itemType)
        try put(raw.itemID, none.itemID, .itemID)
        if case .resolved(_, .any) = reference {
            try c.encode(BrickLink.ColorChoice.any, forKey: .color)
        } else {
            try put(raw.colorID, none.colorID, .color)
        }
        if !reference.isResolved {
            try c.encodeIfPresent(raw.sourceCatalog, forKey: .sourceCatalog)
            try put(raw.itemName, none.itemName, .itemName)
            try put(raw.itemTypeName, none.itemTypeName, .itemTypeName)
            try put(raw.categoryID, none.categoryID, .categoryID)
            try put(raw.categoryName, none.categoryName, .categoryName)
            try put(raw.colorName, none.colorName, .colorName)
        }
        try put(status, blank.status, .status)
        try put(condition, blank.condition, .condition)
        try put(subCondition, blank.subCondition, .subCondition)
        try put(quantity, blank.quantity, .quantity)
        try put(have, blank.have, .have)
        try put(bulkQuantity, blank.bulkQuantity, .bulkQuantity)
        try put(price, blank.price, .price)
        if tierPrices.isUsed { try c.encode(Array(tierPrices), forKey: .tierPrices) }
        try put(sale, blank.sale, .sale)
        try put(cost, blank.cost, .cost)
        try put(comments, blank.comments, .comments)
        try put(remarks, blank.remarks, .remarks)
        try put(retain, blank.retain, .retain)
        try put(stockroom, blank.stockroom, .stockroom)
        try put(reserved, blank.reserved, .reserved)
        try put(lotID, blank.lotID, .lotID)
        try put(alternate, blank.alternate, .alternate)
        try put(alternateID, blank.alternateID, .alternateID)
        try put(counterPart, blank.counterPart, .counterPart)
        try put(markerText, blank.markerText, .markerText)
        try c.encodeIfPresent(markerColor, forKey: .markerColor)
        try c.encodeIfPresent(dateAdded, forKey: .dateAdded)
        try c.encodeIfPresent(dateLastSold, forKey: .dateLastSold)
        try put(customWeight, blank.customWeight, .customWeight)
    }
}

extension BrickLink.TierPrice: Codable {
    private enum CodingKeys: String, CodingKey { case quantity, price }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(quantity: try c.decodeIfPresent(Int.self, forKey: .quantity) ?? 0,
                  price: try c.decodeIfPresent(Double.self, forKey: .price) ?? 0)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(quantity, forKey: .quantity)
        try c.encode(price, forKey: .price)
    }
}

extension BrickLink.MergePolicy: Codable {
    private enum CodingKeys: String, CodingKey { case modes, rounding, currencyCode, tagSeparator }

    /// Unsupported field modes are dropped, as with `init(_:)`.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(try c.decodeIfPresent([BrickLink.LotField: BrickLink.MergeMode].self, forKey: .modes) ?? [:])
        rounding = try c.decodeIfPresent(BrickLink.PricingStrategy.Rounding.self, forKey: .rounding)
        currencyCode = try c.decodeIfPresent(String.self, forKey: .currencyCode) ?? currencyCode
        tagSeparator = try c.decodeIfPresent(String.self, forKey: .tagSeparator) ?? tagSeparator
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(modes, forKey: .modes)
        try c.encodeIfPresent(rounding, forKey: .rounding)
        try c.encode(currencyCode, forKey: .currencyCode)
        try c.encode(tagSeparator, forKey: .tagSeparator)
    }
}

extension BrickLink.PartOutOptions: Codable {
    private enum CodingKeys: String, CodingKey { case quantity, condition, status, extraStatus, inclusions }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = Self()
        self.init(quantity: try c.decodeIfPresent(Int.self, forKey: .quantity) ?? defaults.quantity,
                  condition: try c.decodeIfPresent(BrickLink.Condition.self, forKey: .condition) ?? defaults.condition,
                  status: try c.decodeIfPresent(BrickLink.Status.self, forKey: .status) ?? defaults.status,
                  extraStatus: try c.decodeIfPresent(BrickLink.Status.self, forKey: .extraStatus) ?? defaults.extraStatus,
                  inclusions: try c.decodeIfPresent(Set<BrickLink.PartOutInclusion>.self, forKey: .inclusions) ?? defaults.inclusions)
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(quantity, forKey: .quantity)
        try c.encode(condition, forKey: .condition)
        try c.encode(status, forKey: .status)
        try c.encode(extraStatus, forKey: .extraStatus)
        try c.encode(inclusions.sorted { $0.rawValue < $1.rawValue }, forKey: .inclusions)
    }
}

extension BrickLink {
    /// One number per lot (e.g. suggested prices). Encodes as an object keyed by lot id.
    public struct LotNumbers: Hashable, Sendable, Codable {
        public var values: [Lot.ID: Double]

        public init(_ values: [Lot.ID: Double]) { self.values = values }

        public init(from decoder: any Decoder) throws {
            let raw = try decoder.singleValueContainer().decode([String: Double].self)
            var values: [Lot.ID: Double] = [:]
            for (key, value) in raw {
                guard let id = UUID(uuidString: key) else {
                    throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "“\(key)” isn’t a lot id."))
                }
                values[id] = value
            }
            self.values = values
        }

        public func encode(to encoder: any Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(Dictionary(uniqueKeysWithValues: values.map { ($0.uuidString, $1) }))
        }
    }
}
