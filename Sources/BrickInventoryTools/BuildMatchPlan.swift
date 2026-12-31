import BrickCore

extension BrickLink {
    /// A preview of where the parts and minifigures from one order can go. Indices refer to the
    /// caller's original arrays, not to the order in which builds were prioritized.
    public struct BuildMatchPlan: Sendable {
        public struct Allocation: Hashable, Sendable {
            public let orderIndex: Int
            public let buildIndex: Int
            public let lotIndex: Int
            public let quantity: Int
        }

        public let allocations: [Allocation]
        /// Positive, included order lots in input order, reduced to their unallocated quantities.
        public let leftovers: [Lot]

        /// Prioritize the highest existing completion fraction; ties keep the caller's build order.
        /// A build's specific colors come before its any-color requests. Condition and price aren't
        /// assembly requirements. The purchase's `have` tracks receipt, not previous allocations.
        public init(order: [Lot], builds: [[Lot]]) {
            let (allocations, remaining) = Self.allocate(order: order, builds: builds)
            self.allocations = allocations
            leftovers = order.indices.compactMap { index in
                guard remaining[index] > 0 else { return nil }
                var lot = order[index]
                lot.quantity = remaining[index]
                lot.have = min(lot.have, lot.quantity)
                return lot
            }
        }

        /// Collection checks use the same matching rules without copying every leftover stock lot.
        static func allocate(order: [Lot], builds: [[Lot]]) -> ([Allocation], [Int]) {
            var remaining = order.map { $0.status == .exclude ? 0 : max(0, $0.quantity) }
            var sources: [Key: [Int]] = [:]
            // Consume from the back so repeated requirements never rescan exhausted order lots.
            for index in order.indices.reversed() where remaining[index] > 0 {
                guard let key = Key(order[index]), key.color != .any else { continue }
                sources[key, default: []].append(index)
                if key.type == "P" {
                    var any = key
                    any.color = .any
                    sources[any, default: []].append(index)
                }
            }

            var allocations: [Allocation] = []
            let progress = builds.map { HaveProgress(lots: $0).fraction }
            for build in builds.indices.sorted(by: { progress[$0] > progress[$1] }) {
                let lots = builds[build]
                for anyColor in [false, true] {
                    for (index, lot) in lots.enumerated() where lot.status != .exclude && lot.isMissingItems {
                        guard (lot.colorChoice == .any) == anyColor, let key = Key(lot) else { continue }
                        var need = lot.quantity - lot.have
                        while need > 0, let source = sources[key]?.last {
                            // The exact and wildcard queues draw from the same supply.
                            let count = min(remaining[source], need)
                            if count > 0 {
                                allocations.append(Allocation(orderIndex: source, buildIndex: build,
                                                              lotIndex: index, quantity: count))
                                need -= count
                                remaining[source] -= count
                            }
                            if remaining[source] == 0 { sources[key]?.removeLast() }
                        }
                    }
                }
            }
            return (allocations, remaining)
        }

        private struct Key: Hashable {
            let type: Character
            let id: String
            var color: Lot.MatchKey.ColorKey

            init?(_ lot: Lot) {
                guard let key = lot.matchKey, let type = key.itemTypeID, type == "P" || type == "M" else { return nil }
                self.type = type
                id = key.itemID
                color = type == "M" ? .id(0) : key.color
                if color == .id(Color.invalidID) { return nil }
            }
        }
    }
}
