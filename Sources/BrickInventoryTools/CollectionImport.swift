import BrickCore
import Foundation

extension BrickLink.Lot {
    public var importIdentifier: String {
        if itemTypeID == nil, !colorName.isEmpty { return "\(itemID) · \(colorName)" }
        guard itemTypeID == "P" else { return itemID }
        let color = colorID == BrickLink.Color.invalidID ? colorName : String(colorID)
        return String(localized: "\(itemID) · Color \(color)")
    }

    /// BSX already represents an unspecified condition with X. Don't turn missing data into “New”.
    public var collectionCondition: BrickLink.Condition? {
        get { condition == .any ? nil : condition }
        set { condition = newValue ?? .any }
    }
}

extension BrickLink {
    /// A preview is a snapshot, not an inventory. Each list becomes its own local collection.
    public struct CollectionImport: Sendable {
        public struct List: Identifiable, Sendable {
            public var id: String { name }
            public let name: String
            public fileprivate(set) var lots: [Lot] = []
            public fileprivate(set) var unmatched: [Lot] = []

            public func inventory(currencyCode: String?) -> Inventory {
                var inventory = Inventory(lots: lots, currencyCode: currencyCode ?? Locale.current.currency?.identifier ?? "USD")
                inventory.purpose = .collection
                return inventory
            }

            public func libraryName(fallback: String) -> String {
                let title = name.isEmpty ? fallback : name
                let base = title.replacing(/[\/:]/, with: "-").trimmingCharacters(in: .whitespacesAndNewlines)
                return base.hasPrefix(".") ? "_" + base : base
            }
        }

        public let title: String
        public var requiresLooseConfirmation: Bool
        public var warnings: [String]
        public private(set) var supportsListColumn = false
        public private(set) var omittedFields: [String] = []
        public private(set) var lists: [List] = []
        private var indices: [String: Int] = [:]

        /// A file with uncertain provenance needs an explicit loose-stock decision before import.
        public func confirmedLists(acceptsLooseStock: Bool) -> [List] {
            requiresLooseConfirmation && !acceptsLooseStock ? [] : lists
        }

        public init(title: String, requiresLooseConfirmation: Bool = false, warnings: [String] = []) {
            self.title = title
            self.requiresLooseConfirmation = requiresLooseConfirmation
            self.warnings = warnings
        }

        public mutating func append(_ lot: Lot, list: String = "") {
            let name = list.trimmingCharacters(in: .whitespacesAndNewlines)
            let index = indices[name] ?? lists.count
            if index == lists.count {
                indices[name] = index
                lists.append(List(name: name))
            }
            var lot = lot
            if case var .unresolved(raw) = lot.reference {
                raw.sourceCatalog = title
                lot.reference = .unresolved(raw)
                lists[index].unmatched.append(lot)
            }
            lists[index].lots.append(lot)
        }

        /// Warn rather than consolidate. A matching item/color may be a legitimate separate purchase.
        public func possibleDuplicates(in existing: [Lot] = []) -> Int {
            struct Identity: Hashable {
                let source: String?
                let type: Character?
                let item: String
                let color: UInt32
                let condition: Condition
                init(_ lot: Lot) {
                    source = lot.reference.raw.sourceCatalog
                    type = lot.itemTypeID
                    item = lot.itemID
                    color = lot.colorID
                    condition = lot.condition
                }
            }
            var seen = Set(existing.map(Identity.init))
            var count = 0
            for list in lists {
                for lot in list.lots where !seen.insert(Identity(lot)).inserted { count += 1 }
            }
            return count
        }

        /// nil leaves ordinary spreadsheets to the existing column mapper.
        @concurrent public static func preview(text: String, delimiter: Character, catalog: Catalog?,
                                              locationColumn: Int? = nil, listColumn: Int? = nil) async -> Self? {
            let table = CSV.records(in: text, delimiter: delimiter)
            guard let header = table.rows.first else { return nil }
            let rows = table.rows.dropFirst()
            var result: Self
            let used: Set<String>
            if let sets = brickset(header: header, rows: rows, catalog: catalog, locationColumn: locationColumn) {
                result = sets
                used = ["number", "variant", "minifignumber", "own", "qtyowned", "qtyownedloose", "qtyownednew", "qtyownedused", "usernotes"]
            } else if let lists = rebrickable(header: header, rows: rows, catalog: catalog, locationColumn: locationColumn, listColumn: listColumn) {
                result = lists
                result.supportsListColumn = true
                used = ["part", "color", "quantity", "isspare", "setnumber"]
            } else { return nil }
            result.omittedFields = header.enumerated().compactMap { index, field in
                guard !field.isEmpty, index != locationColumn, index != listColumn, !used.contains(CSV.normalized(field)) else { return nil }
                return field
            }
            if table.hasUnterminatedQuote {
                return Self(title: result.title, warnings: [String(localized: "An unterminated quote may combine multiple rows. Correct the file before importing.")])
            }
            return result
        }
    }
}
