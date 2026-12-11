import BrickCore
import Foundation

extension BrickLink {
    /// Optional parts of a catalog inventory that a part-out can take along.
    public enum PartOutInclusion: String, CaseIterable, Hashable, Sendable, Codable {
        /// Spare pieces packed with the item (BrickLink "extra" entries).
        case extras
        /// Counterpart entries listed beside the parts.
        case counterparts
        /// Alternative parts (BrickLink "alternate" entries), kept as alternate lots.
        case alternates
        /// Sets inside the item are broken into their parts instead of kept whole.
        case subsets
        /// Minifigures are broken into their parts instead of kept whole.
        case minifigures
        /// The item's instructions (the catalog's instructions entry with the same number).
        case instructions
        /// The item's box (the catalog's original-box entry with the same number).
        case box
    }

    /// How an item is broken into lots.
    public struct PartOutOptions: Hashable, Sendable {
        /// Copies of the item; component counts are multiplied by it.
        public var quantity: Int
        public var condition: Condition
        /// The status of the resulting lots.
        public var status: Status
        /// The status of extra pieces, when `inclusions` has `.extras`.
        public var extraStatus: Status
        public var inclusions: Set<PartOutInclusion>

        public init(quantity: Int = 1, condition: Condition = .new, status: Status = .include,
                    extraStatus: Status = .extra, inclusions: Set<PartOutInclusion> = [.extras]) {
            self.quantity = quantity
            self.condition = condition
            self.status = status
            self.extraStatus = extraStatus
            self.inclusions = inclusions
        }
    }
}

extension BrickLink.Item {
    /// How deep nested inventories are followed (guards against a malformed catalog that loops).
    private static let partOutDepthLimit = 8

    /// Whether this inventory component would be broken open rather than kept whole.
    private func breaksOpen(for inclusions: Set<BrickLink.PartOutInclusion>) -> Bool {
        guard hasInventory else { return false }
        switch itemTypeID {
        case "S": return inclusions.contains(.subsets)
        case "M": return inclusions.contains(.minifigures)
        default: return false
        }
    }

    /// The catalog's `typeID` entry with this item's number (instructions, box); never the item itself.
    private func companion(_ typeID: Character) -> BrickLink.Item? {
        typeID == itemTypeID ? nil : catalog.item(typeID: typeID, id: id)
    }

    /// The inclusions that would make a difference for this item (empty when it has no inventory).
    public var partOutInclusions: Set<BrickLink.PartOutInclusion> {
        guard hasInventory else { return [] }
        var found = Set<BrickLink.PartOutInclusion>()
        func scan(_ item: BrickLink.Item, depth: Int) {
            for entry in item.consistsOf {
                if entry.isExtra { found.insert(.extras) }
                if entry.isAlternate { found.insert(.alternates) }
                if entry.isCounterPart { found.insert(.counterparts) }
                let component = BrickLink.Item(catalog: catalog, index: entry.itemIndex)
                if component.hasInventory, depth < Self.partOutDepthLimit {
                    switch component.itemTypeID {
                    case "S": found.insert(.subsets)
                    case "M": found.insert(.minifigures)
                    default: continue
                    }
                    scan(component, depth: depth + 1)
                }
            }
        }
        scan(self, depth: 0)
        if companion("I") != nil { found.insert(.instructions) }
        if companion("O") != nil { found.insert(.box) }
        return found
    }

    /// The item's contents as counts per match key, in catalog order: a pure walk of the catalog's
    /// inventory, without making lots. `color` is the item's own color; components the catalog lists as
    /// colorless but that come in colors take it (an assembly's parts share its color).
    func parts(color: BrickLink.Color? = nil, options: BrickLink.PartOutOptions) -> BrickLink.Tally {
        var tally = BrickLink.Tally()
        guard hasInventory, options.quantity != 0 else { return tally }
        let inclusions = options.inclusions

        func walk(_ item: BrickLink.Item, color parentColor: BrickLink.Color?, copies: Int, asExtra: Bool, depth: Int) {
            for entry in item.consistsOf {
                if entry.isExtra && !inclusions.contains(.extras) { continue }
                if entry.isAlternate && !inclusions.contains(.alternates) { continue }
                if entry.isCounterPart && !inclusions.contains(.counterparts) { continue }

                let component = BrickLink.Item(catalog: catalog, index: entry.itemIndex)
                var color = catalog.colors[entry.colorIndex]
                if color.id == 0, component.itemType?.hasColors == true, let parentColor, parentColor.id != 0 {
                    color = parentColor
                }
                let count = entry.quantity * copies
                let isExtra = asExtra || entry.isExtra

                if depth < Self.partOutDepthLimit, component.breaksOpen(for: inclusions) {
                    walk(component, color: color, copies: count, asExtra: isExtra, depth: depth + 1)
                    continue
                }
                let role: BrickLink.Lot.MatchKey.Role =
                    entry.isCounterPart ? .counterpart : entry.isAlternate ? .alternate(group: entry.alternateID) : .regular
                let key = BrickLink.Lot.MatchKey(
                    itemTypeID: component.itemTypeID, itemID: component.id, color: .id(color.id),
                    condition: options.condition, status: isExtra ? options.extraStatus : options.status, role: role)
                tally.add(count, of: key)
            }
        }
        walk(self, color: color, copies: options.quantity, asExtra: false, depth: 0)

        for (inclusion, typeID) in [(BrickLink.PartOutInclusion.instructions, Character("I")), (.box, "O")]
        where inclusions.contains(inclusion) {
            guard let companion = companion(typeID), let colorless = catalog.color(id: 0) else { continue }
            tally.add(options.quantity, of: .init(itemTypeID: typeID, itemID: companion.id, color: .id(colorless.id),
                                                  condition: options.condition, status: options.status))
        }
        return tally
    }

    /// The item broken into lots, one per match key (`parts(color:options:)` made into lots).
    public func partOut(color: BrickLink.Color? = nil, options: BrickLink.PartOutOptions) -> [BrickLink.Lot] {
        parts(color: color, options: options).makeLots(in: catalog)
    }
}

extension BrickLink.Inventory {
    /// A new inventory holding `item`'s parts.
    public init(partingOut item: BrickLink.Item, color: BrickLink.Color? = nil, options: BrickLink.PartOutOptions) {
        self.init(lots: item.partOut(color: color, options: options))
    }
}
