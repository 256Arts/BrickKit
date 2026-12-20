import BrickCore
import Foundation

// The edit layer's half of combining lots: these pick which lots meet (by `Lot.matchKey`), let a
// `MergePolicy` settle their fields, and add up the item counts themselves.

extension BrickLink.Inventory {
    /// In a collection, the quantities in two drawers are independent even if the stock is identical.
    private struct ConsolidationKey: Hashable {
        let stock: BrickLink.Lot.MatchKey
        let location: String?

        init?(_ lot: BrickLink.Lot, byLocation: Bool) {
            guard let stock = lot.matchKey else { return nil }
            self.stock = stock
            location = byLocation ? lot.collectionLocation : nil
        }
    }

    /// The groups of lots among `ids` that share a consolidation key, each in the order given (repeats dropped), ordered by
    /// their first lot; lots with nothing to combine with are left out. Show these to pick destinations.
    public func consolidationGroups(_ ids: [BrickLink.Lot.ID]) -> [[BrickLink.Lot.ID]] {
        let byID = Dictionary(lots.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var seen = Set<BrickLink.Lot.ID>()
        let byLocation = purpose == .collection
        var order: [ConsolidationKey] = []
        var groups: [ConsolidationKey: [BrickLink.Lot.ID]] = [:]
        for id in ids where seen.insert(id).inserted {
            guard let lot = byID[id], let key = ConsolidationKey(lot, byLocation: byLocation) else { continue }
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(id)
        }
        return order.compactMap { groups[$0]!.count > 1 ? groups[$0] : nil }
    }

    /// Adds `incoming`'s item counts to `target` after merging its fields.
    private static func absorb(_ incoming: BrickLink.Lot, into target: inout BrickLink.Lot, policy: BrickLink.MergePolicy) {
        target.merge(incoming, policy: policy)
        target.quantity += incoming.quantity
        target.have += incoming.have
    }

    // MARK: Edits

    mutating func add(_ newLots: [BrickLink.Lot], consolidatingWith policy: BrickLink.MergePolicy?) -> Edit.Result {
        let byLocation = policy != nil && purpose == .collection
        var policy = policy
        var lastIndex: [ConsolidationKey: Int] = [:]
        if byLocation { policy?[.remarks] = .keep }
        if policy != nil {
            for (i, lot) in lots.enumerated() { if let key = ConsolidationKey(lot, byLocation: byLocation) { lastIndex[key] = i } }
        }
        var inserted: [BrickLink.Lot.ID] = [], combinedInto = Set<BrickLink.Lot.ID>()
        for lot in newLots.map(Self.prepareNew) {
            let key = policy == nil ? nil : ConsolidationKey(lot, byLocation: byLocation)
            if let policy, let key, let i = lastIndex[key] {
                Self.absorb(lot, into: &lots[i], policy: policy)
                combinedInto.insert(lots[i].id)
            } else {
                lots.append(lot)
                inserted.append(lot.id)
                if let key { lastIndex[key] = lots.count - 1 }
            }
        }
        return Edit.Result(changedLots: combinedInto.subtracting(inserted).count + inserted.count, insertedLots: inserted)
    }

    mutating func consolidate(_ ids: [BrickLink.Lot.ID], into destination: BrickLink.ConsolidationDestination,
                              policy: BrickLink.MergePolicy, keepEmptyLots: Bool) -> Edit.Result {
        var policy = policy
        if purpose == .collection { policy[.remarks] = .keep }
        let position = Dictionary(lots.indices.map { (lots[$0].id, $0) }, uniquingKeysWith: { a, _ in a })
        let before = lots
        var removed = Set<BrickLink.Lot.ID>()
        for group in consolidationGroups(ids) {
            guard let target = Self.destination(of: group, destination, lots: lots, position: position) else { continue }
            let t = position[target]!
            for id in group where id != target {
                let i = position[id]!
                Self.absorb(lots[i], into: &lots[t], policy: policy)
                if keepEmptyLots {
                    lots[i].quantity = 0
                    lots[i].have = 0
                } else {
                    removed.insert(id)
                }
            }
        }
        let changed = zip(before, lots).count { $0 != $1 && !removed.contains($1.id) } + removed.count
        lots.removeAll { removed.contains($0.id) }
        return Edit.Result(changedLots: changed)
    }

    private static func destination(of group: [BrickLink.Lot.ID], _ rule: BrickLink.ConsolidationDestination,
                                    lots: [BrickLink.Lot], position: [BrickLink.Lot.ID: Int]) -> BrickLink.Lot.ID? {
        switch rule {
        case .firstGiven: group.first
        case .lastGiven: group.last
        case .earliestInInventory: group.min { position[$0]! < position[$1]! }
        case .latestInInventory: group.max { position[$0]! < position[$1]! }
        // `max` returns the last of equal elements, so compare by hand to keep the earlier one.
        case .largestQuantity: group.reduce(nil as BrickLink.Lot.ID?) { best, id in
                guard let best else { return id }
                return lots[position[id]!].quantity > lots[position[best]!].quantity ? id : best
            }
        case let .picked(chosen): group.first(where: chosen.contains)
        }
    }

    mutating func copyFields(from sources: [BrickLink.Lot], policy: BrickLink.MergePolicy,
                             into ids: Set<BrickLink.Lot.ID>?) -> Edit.Result {
        var byKey: [BrickLink.Lot.MatchKey: [BrickLink.Lot]] = [:]
        for source in sources { if let key = source.matchKey { byKey[key, default: []].append(source) } }
        var changed = 0, skipped = 0
        for i in lots.indices where ids?.contains(lots[i].id) ?? true {
            guard let key = lots[i].matchKey, let matches = byKey[key] else { skipped += 1; continue }
            var lot = lots[i]
            for source in matches where source.id != lot.id { lot.merge(source, policy: policy) }
            if lot != lots[i] {
                lots[i] = lot
                changed += 1
            }
        }
        return Edit.Result(changedLots: changed, skippedLots: skipped)
    }

    mutating func subtract(_ sources: [BrickLink.Lot]) -> Edit.Result {
        let owed = BrickLink.Tally(sources)
        var firstSource: [BrickLink.Lot.MatchKey: BrickLink.Lot] = [:]
        for source in sources { if let key = source.matchKey, firstSource[key] == nil { firstSource[key] = source } }

        var matching: [BrickLink.Lot.MatchKey: [Int]] = [:]
        for (i, lot) in lots.enumerated() { if let key = lot.matchKey { matching[key, default: []].append(i) } }

        var touched = Set<Int>(), inserted: [BrickLink.Lot] = []
        for (key, count) in owed where count > 0 {
            var remaining = count
            let candidates = matching[key] ?? []
            // Fullest first; the sort is stable, so equal lots go in inventory order.
            for i in candidates.sorted(by: { lots[$0].quantity > lots[$1].quantity }) where remaining > 0 {
                let taken = min(remaining, max(lots[i].quantity, 0))
                guard taken > 0 else { continue }
                lots[i].quantity -= taken
                remaining -= taken
                touched.insert(i)
            }
            guard remaining > 0 else { continue }
            if let first = candidates.first {
                lots[first].quantity -= remaining
                touched.insert(first)
            } else {
                var shortfall = Self.prepareNew(firstSource[key]!)
                shortfall.quantity = -remaining
                inserted.append(shortfall)
            }
        }
        lots += inserted
        return Edit.Result(changedLots: touched.count + inserted.count, insertedLots: inserted.map(\.id))
    }

    mutating func partOut(_ ids: Set<BrickLink.Lot.ID>, options: BrickLink.PartOutOptions) -> Edit.Result {
        let keepsLocation = purpose == .collection
        var result: [BrickLink.Lot] = [], inserted: [BrickLink.Lot.ID] = []
        var replaced = 0, skipped = 0
        for lot in lots {
            guard ids.contains(lot.id) else { result.append(lot); continue }
            guard let item = lot.item, item.hasInventory, lot.quantity != 0 else {
                skipped += 1
                result.append(lot)
                continue
            }
            var lotOptions = options
            lotOptions.quantity = lot.quantity
            lotOptions.condition = lot.condition
            lotOptions.status = lot.status
            let parts = item.partOut(color: lot.color, options: lotOptions).map {
                var part = Self.prepareNew($0)
                if keepsLocation { part.remarks = lot.remarks }
                return part
            }
            result += parts
            inserted += parts.map(\.id)
            replaced += 1
        }
        lots = result
        return Edit.Result(changedLots: replaced + inserted.count, skippedLots: skipped, insertedLots: inserted)
    }
}
