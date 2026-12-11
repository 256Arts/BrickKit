import Foundation

extension BrickLink {
    /// Part color codes (LEGO element ids, printed on parts and in instructions) for the whole catalog: each
    /// names an item in one color. Built once from every item's `pccs`, then looked up by binary search.
    public struct PartColorCodes: Sendable {
        public let catalog: Catalog
        /// Sorted by code, then item.
        private let codes: [UInt32]
        private let itemIndexes: [Int32]
        private let colorIndexes: [Int32]

        public init(catalog: Catalog) {
            self.catalog = catalog
            var entries: [(code: UInt32, item: Int32, color: Int32)] = []
            for index in catalog.items.indices {
                for pcc in Item(catalog: catalog, index: index).pccs {
                    entries.append((pcc.code, Int32(index), Int32(pcc.colorIndex)))
                }
            }
            entries.sort { ($0.code, $0.item) < ($1.code, $1.item) }
            codes = entries.map(\.code)
            itemIndexes = entries.map(\.item)
            colorIndexes = entries.map(\.color)
        }

        /// The item and color a code names (the first, should the catalog list it twice).
        public subscript(code: UInt32) -> (item: Item, color: Color)? {
            matches(code).first
        }

        /// Every item and color listed under `code`.
        public func matches(_ code: UInt32) -> [(item: Item, color: Color)] {
            entries(code).map { (Item(catalog: catalog, index: $0.itemIndex), catalog.colors[$0.colorIndex]) }
        }

        /// Item and color indexes listed under `code`.
        func entries(_ code: UInt32) -> [(itemIndex: Int, colorIndex: Int)] {
            var lo = 0, hi = codes.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if codes[mid] < code { lo = mid + 1 } else { hi = mid }
            }
            var result: [(itemIndex: Int, colorIndex: Int)] = []
            while lo < codes.count, codes[lo] == code {
                result.append((Int(itemIndexes[lo]), Int(colorIndexes[lo])))
                lo += 1
            }
            return result
        }
    }
}
