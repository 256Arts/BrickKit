import BrickCore
import Foundation

extension BrickLink {
    /// A column of the lot table: how to read, show, sort, filter and edit one aspect of a lot.
    ///
    /// Cases are grouped the way a reader scans a lot: the row itself, what the item is, how many,
    /// what it sells for, how the store keeps it, how heavy it is, and bookkeeping.
    public enum LotField: String, CaseIterable, Hashable, Sendable, Identifiable {
        // The row
        case index, status, picture
        // The item
        case itemID, description, alternateIDs, itemType, category, yearReleased, color, condition
        // Counts
        case quantity, quantityOrig, quantityDiff, have, bulk
        // Money
        case price, priceOrig, priceDiff, total, cost, sale
        case tierQ1, tierP1, tierQ2, tierP2, tierQ3, tierP3
        // Store keeping
        case lotID, retain, stockroom, reserved, remarks, comments
        // Weight
        case weight, totalWeight
        // Bookkeeping
        case marker, dateAdded, dateLastSold

        /// What kind of value a field holds, which decides how it's shown, compared and filtered.
        public enum Kind: Hashable, Sendable {
            case text, enumeration, date, integer, currency, weight, picture
        }

        public var id: Self { self }

        /// A stable, non-localized name (for persisting column choices).
        public var key: String { rawValue }

        public var title: String {
            switch self {
            case .index: String(localized: "Position")
            case .status: String(localized: "Status")
            case .picture: String(localized: "Image")
            case .itemID: String(localized: "Item ID")
            case .description: String(localized: "Name")
            case .alternateIDs: String(localized: "Other IDs")
            case .itemType: String(localized: "Type")
            case .category: String(localized: "Category")
            case .yearReleased: String(localized: "Year")
            case .color: String(localized: "Color")
            case .condition: String(localized: "Condition")
            case .quantity: String(localized: "Quantity")
            case .quantityOrig: String(localized: "Previous Quantity")
            case .quantityDiff: String(localized: "Quantity Change")
            case .have: String(localized: "Have")
            case .bulk: String(localized: "Bulk")
            case .price: String(localized: "Price")
            case .priceOrig: String(localized: "Previous Price")
            case .priceDiff: String(localized: "Price Change")
            case .total: String(localized: "Total")
            case .cost: String(localized: "Cost")
            case .sale: String(localized: "Sale")
            case .tierQ1: String(localized: "Tier 1 Quantity")
            case .tierP1: String(localized: "Tier 1 Price")
            case .tierQ2: String(localized: "Tier 2 Quantity")
            case .tierP2: String(localized: "Tier 2 Price")
            case .tierQ3: String(localized: "Tier 3 Quantity")
            case .tierP3: String(localized: "Tier 3 Price")
            case .lotID: String(localized: "Lot ID")
            case .retain: String(localized: "Retain")
            case .stockroom: String(localized: "Stockroom")
            case .reserved: String(localized: "Reserved For")
            case .remarks: String(localized: "Remarks")
            case .comments: String(localized: "Comments")
            case .weight: String(localized: "Weight")
            case .totalWeight: String(localized: "Total Weight")
            case .marker: String(localized: "Marker")
            case .dateAdded: String(localized: "Added")
            case .dateLastSold: String(localized: "Last Sold")
            }
        }

        public var kind: Kind {
            switch self {
            case .picture: .picture
            case .status, .condition, .retain, .stockroom: .enumeration
            case .dateAdded, .dateLastSold: .date
            case .weight, .totalWeight: .weight
            case .price, .priceOrig, .priceDiff, .total, .cost, .tierP1, .tierP2, .tierP3: .currency
            case .index, .yearReleased, .quantity, .quantityOrig, .quantityDiff, .have, .bulk, .sale,
                 .tierQ1, .tierQ2, .tierQ3, .lotID: .integer
            case .itemID, .description, .alternateIDs, .itemType, .category, .color, .reserved, .remarks,
                 .comments, .marker: .text
            }
        }

        /// Whether the user can change the value in place. Derived values (totals, the difference base, catalog
        /// facts) are read-only; item and color change through the catalog picker.
        public var isEditable: Bool {
            switch self {
            case .index, .picture, .itemID, .color, .description, .alternateIDs, .itemType, .category, .yearReleased,
                 .quantityOrig, .priceOrig, .total, .lotID, .dateAdded, .dateLastSold:
                false
            default:
                true
            }
        }

        public var isFilterable: Bool { kind != .picture }

        /// The choices of an enumeration field, in the order a menu lists them. Empty for other kinds.
        public var enumValues: [(value: Int, name: String)] {
            switch self {
            case .status: Status.allCases.sorted { $0.sortRank < $1.sortRank }.map { ($0.fieldValue, $0.fieldName) }
            case .condition: Condition.allCases.map { ($0.fieldValue, $0.fieldName) }
            case .stockroom: Stockroom.allCases.map { ($0.fieldValue, $0.fieldName) }
            case .retain: [(0, String(localized: "No")), (1, String(localized: "Yes"))]
            default: []
            }
        }

        func enumValue(_ row: Inventory.Row) -> Int? {
            switch self {
            case .status: row.lot.status.fieldValue
            case .condition: row.lot.condition.fieldValue
            case .stockroom: row.lot.stockroom.fieldValue
            case .retain: row.lot.retain ? 1 : 0
            default: nil
            }
        }

        /// The display name of an enumeration field's current value.
        func enumName(_ row: Inventory.Row) -> String? {
            guard let value = enumValue(row) else { return nil }
            return enumValues.first { $0.value == value }?.name
        }

        // MARK: Reading

        /// The value of a number field (integer, currency or weight); `nil` for other kinds and for
        /// difference-base fields of lots that have no base.
        public func number(_ row: Inventory.Row) -> Double? {
            let lot = row.lot
            switch self {
            case .index: return Double(row.index + 1)
            case .yearReleased: return lot.item?.yearReleased.map(Double.init)
            case .quantity: return Double(lot.quantity)
            case .quantityOrig: return row.base.map { Double($0.quantity) }
            case .quantityDiff: return row.base.map { Double(lot.quantity - $0.quantity) }
            case .have: return Double(lot.have)
            case .bulk: return Double(lot.bulkQuantity)
            case .price: return lot.price
            case .priceOrig: return row.base?.price
            case .priceDiff: return row.base.map { lot.price - $0.price }
            case .total: return lot.total
            case .cost: return lot.cost
            case .sale: return Double(lot.sale)
            case .tierQ1, .tierQ2, .tierQ3: return Double(lot.tierPrices[tierIndex!].quantity)
            case .tierP1, .tierP2, .tierP3: return lot.tierPrices[tierIndex!].price
            case .lotID: return Double(lot.lotID)
            case .weight: return lot.weight
            case .totalWeight: return lot.totalWeight
            default: return nil
            }
        }

        public func date(_ row: Inventory.Row) -> Date? {
            switch self {
            case .dateAdded: row.lot.dateAdded
            case .dateLastSold: row.lot.dateLastSold
            default: nil
            }
        }

        /// The text of a text field, or the name of an enumeration field's value; `nil` otherwise.
        public func text(_ row: Inventory.Row) -> String? {
            let lot = row.lot
            switch self {
            case .itemID: return lot.itemID
            case .description: return lot.itemName
            case .alternateIDs: return lot.item?.alternateIDs ?? ""
            case .itemType: return lot.itemTypeName
            case .category: return lot.categoryName
            case .color: return lot.colorName
            case .reserved: return lot.reserved
            case .remarks: return lot.remarks
            case .comments: return lot.comments
            case .marker: return lot.markerText
            default: return kind == .enumeration ? enumName(row) : nil
            }
        }

        /// The value as a table cell shows it.
        public func displayText(_ row: Inventory.Row) -> String {
            switch kind {
            case .picture: return ""
            case .text, .enumeration: return text(row) ?? ""
            case .date: return date(row)?.formatted(date: .abbreviated, time: .omitted) ?? ""
            case .integer:
                switch self {
                case .yearReleased:
                    guard let from = row.lot.item?.yearReleased else { return "" }
                    let to = row.lot.item?.yearLastProduced ?? from
                    return to == from ? String(from) : "\(from)–\(to)"
                case .lotID: return row.lot.lotID == 0 ? "" : String(row.lot.lotID)
                case .index: return String(row.index + 1)
                default: return number(row).map { Int($0).formatted() } ?? ""
                }
            case .currency:
                return number(row)?.formatted(.number.precision(.fractionLength(2 ... 3))) ?? ""
            case .weight:
                guard let grams = number(row), grams > 0 else { return "" }
                return Measurement(value: grams, unit: UnitMass.grams).formatted(.measurement(width: .abbreviated, usage: .asProvided,
                                                                                               numberFormatStyle: .number.precision(.fractionLength(0 ... 2))))
            }
        }

        /// Unformatted text for searching: numbers without grouping, so "1000" finds 1000.
        func searchText(_ row: Inventory.Row) -> String {
            switch kind {
            case .integer: number(row).map { String(Int($0)) } ?? ""
            case .currency, .weight: number(row).map { $0.formatted(.number.grouping(.never).precision(.fractionLength(0 ... 3))) } ?? ""
            default: displayText(row)
            }
        }

        // MARK: Sorting

        public func compare(_ a: Inventory.Row, _ b: Inventory.Row) -> ComparisonResult {
            switch self {
            case .status:
                // Part-out alternates and counterparts sit after the lots they belong with.
                return chain(ordered(a.lot.status.sortRank, b.lot.status.sortRank),
                             ordered(a.lot.counterPart ? 1 : 0, b.lot.counterPart ? 1 : 0),
                             ordered(a.lot.alternateID, b.lot.alternateID),
                             ordered(a.lot.alternate ? 1 : 0, b.lot.alternate ? 1 : 0))
            case .picture:
                // Resolved items first; then similar-looking lots together: by color, then item.
                return chain(ordered(a.lot.item == nil ? 1 : 0, b.lot.item == nil ? 1 : 0),
                             a.lot.colorName.localizedStandardCompare(b.lot.colorName),
                             a.lot.itemID.localizedStandardCompare(b.lot.itemID))
            case .marker:
                // Marked lots first, grouped by marker hue, then by marker text.
                return chain(ordered(a.lot.isMarked ? 0 : 1, b.lot.isMarked ? 0 : 1),
                             ordered(a.lot.markerColor?.hueKey ?? -1, b.lot.markerColor?.hueKey ?? -1),
                             a.lot.markerText.localizedStandardCompare(b.lot.markerText))
            case .condition:
                return chain(ordered(a.lot.condition.fieldValue, b.lot.condition.fieldValue),
                             ordered(a.lot.subCondition.sortRank, b.lot.subCondition.sortRank))
            case .itemID:
                return chain(a.lot.itemID.localizedStandardCompare(b.lot.itemID),
                             ordered(a.lot.itemTypeID.map(String.init) ?? "", b.lot.itemTypeID.map(String.init) ?? ""))
            default:
                break
            }
            switch kind {
            case .text: return (text(a) ?? "").localizedStandardCompare(text(b) ?? "")
            case .enumeration: return ordered(enumValue(a) ?? -1, enumValue(b) ?? -1)
            case .date: return ordered(date(a) ?? .distantPast, date(b) ?? .distantPast)
            case .integer, .currency, .weight: return ordered(number(a) ?? -.infinity, number(b) ?? -.infinity)
            case .picture: return .orderedSame
            }
        }

        // MARK: Editing

        /// Sets a number field. Change fields (`quantityDiff`, `priceDiff`) are relative to `base`, and do nothing
        /// without one. Money and tier quantities can't go below 0. Read-only fields are ignored.
        public func setNumber(_ value: Double, on lot: inout Lot, base: Lot?) {
            guard value.isFinite else { return }
            let whole = Int(value.rounded())
            switch self {
            case .quantity: lot.quantity = whole
            case .quantityDiff: if let base { lot.quantity = base.quantity + whole }
            case .have: lot.have = whole
            case .bulk: lot.bulkQuantity = whole
            case .price: lot.price = max(0, value)
            case .priceDiff: if let base { lot.price = max(0, base.price + value) }
            case .cost: lot.cost = max(0, value)
            case .sale: lot.sale = whole
            case .tierQ1, .tierQ2, .tierQ3: lot.tierPrices[tierIndex!].quantity = max(0, whole)
            case .tierP1, .tierP2, .tierP3: lot.tierPrices[tierIndex!].price = max(0, value)
            case .weight: lot.customWeight = value
            case .totalWeight: lot.totalWeight = value
            default: break
            }
        }

        /// Sets a free-text field; other fields are ignored.
        public func setText(_ value: String, on lot: inout Lot) {
            switch self {
            case .reserved: lot.reserved = value
            case .remarks: lot.remarks = value
            case .comments: lot.comments = value
            case .marker: lot.markerText = value
            default: break
            }
        }

        /// Which of the three price breaks a tier field belongs to.
        private var tierIndex: Int? {
            switch self {
            case .tierQ1, .tierP1: 0
            case .tierQ2, .tierP2: 1
            case .tierQ3, .tierP3: 2
            default: nil
            }
        }
    }
}

// MARK: - Field values of the lot enums

extension BrickLink.Status {
    var fieldValue: Int {
        switch self {
        case .include: 0
        case .exclude: 1
        case .extra: 2
        }
    }

    /// Sorts by how much a lot counts: included, then extra, then excluded.
    var sortRank: Int {
        switch self {
        case .include: 0
        case .extra: 1
        case .exclude: 2
        }
    }

    var fieldName: String {
        switch self {
        case .include: String(localized: "Include")
        case .exclude: String(localized: "Exclude")
        case .extra: String(localized: "Extra")
        }
    }
}

extension BrickLink.Condition {
    var fieldValue: Int {
        switch self {
        case .new: 0
        case .used: 1
        case .any: 2
        }
    }

    var fieldName: String {
        switch self {
        case .new: String(localized: "New")
        case .used: String(localized: "Used")
        case .any: String(localized: "Any")
        }
    }
}

extension BrickLink.Stockroom {
    var fieldValue: Int {
        switch self {
        case .none: 0
        case .a: 1
        case .b: 2
        case .c: 3
        }
    }

    var fieldName: String {
        switch self {
        case .none: String(localized: "None")
        case .a: "A"
        case .b: "B"
        case .c: "C"
        }
    }
}

extension BrickLink.SubCondition {
    var sortRank: Int {
        switch self {
        case .none: 0
        case .sealed: 1
        case .complete: 2
        case .incomplete: 3
        }
    }
}

extension BrickLink.RGBA {
    /// Orders colors around the color wheel (greys first, by lightness).
    var hueKey: Double {
        let r = Double(red) / 255, g = Double(green) / 255, b = Double(blue) / 255
        let high = max(r, g, b), low = min(r, g, b), spread = high - low
        guard spread > 0.0001 else { return high / 10 }
        let hue: Double = switch high {
        case r: ((g - b) / spread).truncatingRemainder(dividingBy: 6)
        case g: (b - r) / spread + 2
        default: (r - g) / spread + 4
        }
        return 1 + (hue < 0 ? hue + 6 : hue)
    }
}

// MARK: - Comparison helpers

func ordered<T: Comparable>(_ a: T, _ b: T) -> ComparisonResult {
    a == b ? .orderedSame : a < b ? .orderedAscending : .orderedDescending
}

/// The first result that isn't a tie.
func chain(_ results: ComparisonResult...) -> ComparisonResult {
    results.first { $0 != .orderedSame } ?? .orderedSame
}
