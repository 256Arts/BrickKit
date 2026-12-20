import BrickCore
import Foundation

extension BrickLink {
    /// A read-only pick list for the outstanding quantities of one build. Only loose parts and
    /// minifigures count; sets are never parted out. Condition is informative, not a build constraint.
    public struct CollectionCheck: Sendable {
        public struct Line: Identifiable, Sendable {
            public var id: Lot.ID { lot.id }
            /// The original collection lot (pick) or build lot (shortage), with its identity intact.
            public let lot: Lot
            public let quantity: Int
        }

        public struct Location: Identifiable, Sendable {
            public var id: String { name }
            public let name: String
            public let picks: [Line]
        }

        public let locations: [Location]
        public let missing: [Line]
        public let pickCount: Int
        public let missingCount: Int

        public init(build: [Lot], collection: [Lot]) {
            let (allocations, _) = BuildMatchPlan.allocate(order: collection, builds: [build])
            var picked: [Int: Int] = [:]
            var shortages = build.map { $0.status != .exclude && $0.isMissingItems ? $0.quantity - $0.have : 0 }
            for allocation in allocations {
                picked[allocation.orderIndex, default: 0] += allocation.quantity
                shortages[allocation.lotIndex] -= allocation.quantity
            }

            // One stock lot can satisfy several build rows. Show a single pick at its actual location.
            let picks = picked.keys.sorted().map { Line(lot: collection[$0], quantity: picked[$0, default: 0]) }
            locations = Dictionary(grouping: picks, by: \.lot.collectionLocation)
                .map { Location(name: $0.key, picks: $0.value) }
                .sorted { lhs, rhs in
                    if lhs.name.isEmpty != rhs.name.isEmpty { return rhs.name.isEmpty }
                    return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                }
            missing = build.indices.compactMap { index in
                shortages[index] > 0 ? Line(lot: build[index], quantity: shortages[index]) : nil
            }
            pickCount = picked.values.reduce(0, +)
            missingCount = shortages.reduce(0, +)
        }
    }
}
