import BrickCore
import Foundation

extension BrickLink.Lot {
    /// What makes two lots the same stock, so one can stand in for the other: consolidating, adding with
    /// consolidation, copying fields, subtracting and parting out all match lots by this key. Collection
    /// consolidation also requires the same physical location.
    ///
    /// The key is built from BrickLink ids rather than catalog handles, so it means the same thing across
    /// catalogs and for unresolved lots. It covers what a buyer or a set inventory would tell apart: the item,
    /// the color decision, condition, sub-condition, the lot's status (counted, extra, excluded are kept apart so
    /// combining never changes what counts) and the lot's role in a set inventory (regular, alternate, counterpart).
    /// Prices, remarks, store bookkeeping and the like are not part of it; a `MergePolicy` decides those.
    public struct MatchKey: Hashable, Sendable {
        /// The color side of a key: "any color" (wanted lots) is its own key, never equal to a real color.
        public enum ColorKey: Hashable, Sendable {
            case any
            /// A BrickLink color id; `Color.invalidID` for an unresolved lot whose source named no color.
            case id(UInt32)
        }

        /// How a lot takes part in a set inventory.
        public enum Role: Hashable, Sendable {
            case regular
            /// One of a group of interchangeable alternatives (BrickLink's "alternate", with its match id).
            case alternate(group: Int)
            /// A counterpart part (BrickLink inventories list these alongside the parts they complement).
            case counterpart
        }

        public var itemTypeID: Character?
        public var itemID: String
        public var color: ColorKey
        public var condition: BrickLink.Condition
        public var subCondition: BrickLink.SubCondition
        public var status: BrickLink.Status
        public var role: Role

        public init(itemTypeID: Character?, itemID: String, color: ColorKey,
                    condition: BrickLink.Condition = .new, subCondition: BrickLink.SubCondition = .none,
                    status: BrickLink.Status = .include, role: Role = .regular) {
            self.itemTypeID = itemTypeID
            self.itemID = itemID
            self.color = color
            self.condition = condition
            self.subCondition = subCondition
            self.status = status
            self.role = role
        }

        /// A new lot of `quantity` with this key. With a catalog that knows the item and color the lot is
        /// resolved; otherwise it keeps the ids as an unresolved reference.
        public func makeLot(quantity: Int, in catalog: BrickLink.Catalog?) -> BrickLink.Lot {
            var lot = BrickLink.Lot(reference: reference(in: catalog))
            lot.quantity = quantity
            lot.condition = condition
            lot.subCondition = subCondition
            lot.status = status
            switch role {
            case .regular: break
            case let .alternate(group): (lot.alternate, lot.alternateID) = (true, group)
            case .counterpart: lot.counterPart = true
            }
            return lot
        }

        private func reference(in catalog: BrickLink.Catalog?) -> BrickLink.Reference {
            if let typeID = itemTypeID, let item = catalog?.item(typeID: typeID, id: itemID) {
                switch color {
                case .any where item.itemType?.hasColors == true:
                    return .resolved(item, .any)
                case let .id(id):
                    if let color = item.catalog.color(id: id) { return .resolved(item, .color(color)) }
                default:
                    break
                }
            }
            var raw = BrickLink.RawReference(itemTypeID: itemTypeID, itemID: itemID)
            if case let .id(id) = color { raw.colorID = id }
            return .unresolved(raw)
        }
    }

    /// A missing item or unmapped external identifier matches nothing. In particular a foreign
    /// identifier can happen to be identical to the BrickLink ID of unrelated stock.
    public var matchKey: MatchKey? {
        guard !itemID.isEmpty else { return nil }
        if case let .unresolved(raw) = reference, raw.sourceCatalog != nil { return nil }
        let color: MatchKey.ColorKey = colorChoice == .any ? .any : .id(colorID)
        let role: MatchKey.Role = counterPart ? .counterpart : alternate ? .alternate(group: alternateID) : .regular
        return MatchKey(itemTypeID: itemTypeID, itemID: itemID, color: color, condition: condition,
                        subCondition: subCondition, status: status, role: role)
    }

    /// Whether `other` is a different lot of the same stock (equal match keys).
    public func isSameStock(as other: BrickLink.Lot) -> Bool {
        id != other.id && matchKey != nil && matchKey == other.matchKey
    }
}

extension BrickLink {
    /// Item counts per match key, remembering the order keys were first added (so lots come out in the
    /// order a catalog or a document listed them). Counts for one key add up; zero counts are kept until
    /// lots are made.
    struct Tally: Hashable, Sendable, Sequence {
        typealias Element = (key: Lot.MatchKey, count: Int)

        private(set) var keys: [Lot.MatchKey] = []
        private var counts: [Lot.MatchKey: Int] = [:]

        init() {}

        init(_ lots: some Sequence<Lot>) {
            for lot in lots {
                if let key = lot.matchKey { add(lot.quantity, of: key) }
            }
        }

        mutating func add(_ count: Int, of key: Lot.MatchKey) {
            if let existing = counts[key] {
                counts[key] = existing + count
            } else {
                keys.append(key)
                counts[key] = count
            }
        }

        func makeIterator() -> some IteratorProtocol<Element> {
            keys.lazy.map { (key: $0, count: counts[$0]!) }.makeIterator()
        }

        /// One lot per key with a non-zero count, in order.
        func makeLots(in catalog: Catalog?) -> [Lot] {
            compactMap { $0.count == 0 ? nil : $0.key.makeLot(quantity: $0.count, in: catalog) }
        }
    }
}
