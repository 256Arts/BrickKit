import BrickCore

extension BrickLink {
    /// Optional content a part-out can add to an item's plain parts list. An item offers only the ones its catalog
    /// data makes meaningful (`Item.partOutInclusions`). Raw values are stable, so a set can be persisted.
    public enum PartOutInclusion: String, CaseIterable, Hashable, Sendable, Codable {
        /// Spare parts packed with the item. Offered when it has any; how they're added is
        /// `PartOutOptions.extraParts`, so this case only matters for availability.
        case extras
        /// Entries BrickLink lists with the inventory as counterparts rather than as contents.
        case counterparts
        /// Parts that may replace others in some copies of the item.
        case alternates
        /// Smaller sets inside the set, as their parts instead of one lot each.
        case subsets
        /// Minifigures, as their parts instead of one lot each.
        case minifigures
        /// The item's instruction booklet (a catalog entry of type I with the same number).
        case instructions
        /// The item's original box (a catalog entry of type O with the same number).
        case box
    }

    /// How to part out an item.
    public struct PartOutOptions: Hashable, Sendable {
        /// How many of the item to part out.
        public var quantity: Int
        public var condition: Condition
        /// `.include` keeps extra parts as normal lots, `.extra` marks them, `.exclude` drops them.
        public var extraParts: Status
        /// What to add besides the plain parts.
        public var inclusions: Set<PartOutInclusion>
        /// Combine results that would be indistinguishable lots (same item, color and flags) into one.
        public var mergesEqualLots: Bool
        /// Status of the resulting lots.
        public var status: Status

        public init(quantity: Int = 1, condition: Condition = .new, extraParts: Status = .extra,
                    inclusions: Set<PartOutInclusion> = [], mergesEqualLots: Bool = true, status: Status = .include) {
            self.quantity = quantity
            self.condition = condition
            self.extraParts = extraParts
            self.inclusions = inclusions
            self.mergesEqualLots = mergesEqualLots
            self.status = status
        }
    }
}

// MARK: - Availability

extension BrickLink.Item {
    /// The inclusions that would change this item's part-out: flags present in its inventory (and in the inventories
    /// of the sets and minifigures inside it, which break open when asked), nested sets/minifigures to break open, and
    /// matching instructions/box entries. Empty for items without an inventory.
    public var partOutInclusions: Set<BrickLink.PartOutInclusion> {
        guard hasInventory else { return [] }
        var found: Set<BrickLink.PartOutInclusion> = []
        var visited: Set<Int> = []
        collectInclusions(into: &found, visited: &visited)
        if let code = itemTypeID, code != Self.instructionsTypeID, catalog.item(typeID: Self.instructionsTypeID, id: id) != nil {
            found.insert(.instructions)
        }
        if let code = itemTypeID, code != Self.boxTypeID, catalog.item(typeID: Self.boxTypeID, id: id) != nil {
            found.insert(.box)
        }
        return found
    }

    private func collectInclusions(into found: inout Set<BrickLink.PartOutInclusion>, visited: inout Set<Int>) {
        guard visited.insert(index).inserted else { return }
        for entry in consistsOf {
            if entry.isExtra { found.insert(.extras) }
            if entry.isCounterPart { found.insert(.counterparts) }
            if entry.isAlternate { found.insert(.alternates) }
            let component = catalog.items[entry.itemIndex]
            if let nested = component.breakableKind {
                found.insert(nested)
                component.collectInclusions(into: &found, visited: &visited)
            }
        }
    }

    static let instructionsTypeID: Character = "I"
    static let boxTypeID: Character = "O"

    /// The inclusion that opens this item up when it's found inside another one, if any.
    var breakableKind: BrickLink.PartOutInclusion? {
        guard hasInventory else { return nil }
        switch itemTypeID {
        case "S": return .subsets
        case "M": return .minifigures
        default: return nil
        }
    }
}

// MARK: - Expanding

extension BrickLink.Item {
    /// The lots this item breaks into: its catalog inventory times `options.quantity`, opening nested sets and
    /// minifigures as `options.inclusions` asks. A component listed without a color (the "not applicable" color) takes
    /// `color` when it's a colored item type. Empty if the item has no inventory.
    public func partOut(color: BrickLink.Color? = nil, options: BrickLink.PartOutOptions) -> [BrickLink.Lot] {
        guard hasInventory, options.quantity != 0 else { return [] }
        var expansion = PartOutExpansion(options: options)
        expansion.expand(self, color: color, multiplier: options.quantity, asExtra: false, path: [])
        for (inclusion, typeID) in [(BrickLink.PartOutInclusion.instructions, Self.instructionsTypeID), (.box, Self.boxTypeID)]
        where options.inclusions.contains(inclusion) && itemTypeID != typeID {
            if let companion = catalog.item(typeID: typeID, id: id) {
                expansion.add(companion, color: catalog.color(id: 0), quantity: options.quantity, asExtra: false, entry: nil)
            }
        }
        return expansion.lots
    }
}

/// Accumulates the lots of one part-out.
private struct PartOutExpansion {
    let options: BrickLink.PartOutOptions
    private(set) var lots: [BrickLink.Lot] = []
    /// Lot position by merge key, when merging.
    private var positions: [Key: Int] = [:]

    private struct Key: Hashable {
        var item: BrickLink.Item
        var colorIndex: Int?
        var isExtra: Bool
        var alternateID: Int?
        var isCounterPart: Bool
    }

    init(options: BrickLink.PartOutOptions) {
        self.options = options
    }

    /// `path` holds the items being expanded above this one, so a malformed catalog can't recurse forever.
    mutating func expand(_ item: BrickLink.Item, color parentColor: BrickLink.Color?, multiplier: Int, asExtra: Bool, path: Set<Int>) {
        let path = path.union([item.index])
        let catalog = item.catalog
        for entry in item.consistsOf {
            if entry.isCounterPart, !options.inclusions.contains(.counterparts) { continue }
            if entry.isAlternate, !options.inclusions.contains(.alternates) { continue }
            let isExtra = asExtra || entry.isExtra
            if isExtra, options.extraParts == .exclude { continue }

            let component = catalog.items[entry.itemIndex]
            var color: BrickLink.Color? = catalog.colors[entry.colorIndex]
            if color?.id == 0, component.itemType?.hasColors == true, let parentColor, parentColor.id != 0 {
                color = parentColor
            }
            let quantity = entry.quantity * multiplier

            if let kind = component.breakableKind, options.inclusions.contains(kind), !path.contains(component.index) {
                expand(component, color: color, multiplier: quantity, asExtra: isExtra, path: path)
            } else {
                add(component, color: color, quantity: quantity, asExtra: isExtra, entry: entry)
            }
        }
    }

    mutating func add(_ item: BrickLink.Item, color: BrickLink.Color?, quantity: Int, asExtra: Bool, entry: BrickLink.ConsistsOf?) {
        let markedExtra = asExtra && options.extraParts == .extra
        let alternateID = entry.flatMap { $0.isAlternate ? $0.alternateID : nil }
        let isCounterPart = entry?.isCounterPart ?? false
        let key = Key(item: item, colorIndex: color?.index, isExtra: markedExtra, alternateID: alternateID, isCounterPart: isCounterPart)

        if options.mergesEqualLots, let position = positions[key] {
            lots[position].quantity += quantity
            return
        }
        var lot = BrickLink.Lot(item: item, color: color)
        lot.quantity = quantity
        lot.condition = options.condition
        lot.status = markedExtra ? .extra : options.status
        lot.alternate = alternateID != nil
        lot.alternateID = alternateID ?? 0
        lot.counterPart = isCounterPart
        if options.mergesEqualLots { positions[key] = lots.count }
        lots.append(lot)
    }
}

extension BrickLink.Inventory {
    /// A new inventory holding the part-out of `item`.
    public init(partingOut item: BrickLink.Item, color: BrickLink.Color? = nil, options: BrickLink.PartOutOptions) {
        self.init(lots: item.partOut(color: color, options: options))
    }
}
