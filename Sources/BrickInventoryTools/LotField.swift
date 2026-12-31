import BrickCore
import Foundation

extension BrickLink {
    /// A column of the lot table: how to read, show, sort, filter and edit one aspect of a lot.
    ///
    /// Cases are grouped the way a reader scans a lot: the row itself, what the item is, how many,
    /// what it sells for, how the store keeps it, how heavy it is, and bookkeeping.
    public enum LotField: String, CaseIterable, Hashable, Sendable, Identifiable, Codable, CodingKeyRepresentable {
        // The row
        case index, status, picture
        // The item
        case itemID, description, alternateIDs, itemType, category, yearReleased, color, condition
        // How many
        case quantity, quantityOrig, quantityDiff, have, bulk
        // Money
        case price, priceOrig, priceDiff, total, cost, sale
        case tierQ1, tierP1, tierQ2, tierP2, tierQ3, tierP3
        // The store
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
            case .index: String(localized: "Index")
            case .status: String(localized: "Status")
            case .picture: String(localized: "Picture")
            case .itemID: String(localized: "Item ID")
            case .description: String(localized: "Description")
            case .alternateIDs: String(localized: "Alternate IDs")
            case .itemType: String(localized: "Item Type")
            case .category: String(localized: "Category")
            case .yearReleased: String(localized: "Year Released")
            case .color: String(localized: "Color")
            case .condition: String(localized: "Condition")
            case .quantity: String(localized: "Quantity")
            case .quantityOrig: String(localized: "Original Quantity")
            case .quantityDiff: String(localized: "Quantity Change")
            case .have: String(localized: "Have")
            case .bulk: String(localized: "Bulk")
            case .price: String(localized: "Price")
            case .priceOrig: String(localized: "Original Price")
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
            case .reserved: String(localized: "Reserved")
            case .remarks: String(localized: "Remarks")
            case .comments: String(localized: "Comments")
            case .weight: String(localized: "Weight")
            case .totalWeight: String(localized: "Total Weight")
            case .marker: String(localized: "Marker")
            case .dateAdded: String(localized: "Date Added")
            case .dateLastSold: String(localized: "Date Last Sold")
            }
        }

        public var kind: Kind {
            switch self {
            case .picture: .picture
            case .itemID, .description, .alternateIDs, .itemType, .category, .color, .reserved, .remarks, .comments, .marker: .text
            case .status, .condition, .retain, .stockroom: .enumeration
            case .price, .priceOrig, .priceDiff, .total, .cost, .tierP1, .tierP2, .tierP3: .currency
            case .weight, .totalWeight: .weight
            case .dateAdded, .dateLastSold: .date
            case .index, .yearReleased, .quantity, .quantityOrig, .quantityDiff, .have, .bulk, .sale,
                 .tierQ1, .tierQ2, .tierQ3, .lotID: .integer
            }
        }

        /// Whether the table edits this field in place: text through `setText`, numbers through `setNumber`,
        /// choices through `InventoryEdit.set`. Derived and catalog values aren't editable.
        public var isEditable: Bool {
            switch self {
            case .index, .picture, .itemID, .description, .alternateIDs, .itemType, .category, .yearReleased, .color,
                 .quantityOrig, .priceOrig, .total, .lotID, .dateAdded, .dateLastSold:
                false
            default:
                true
            }
        }

        /// Whether the filter can test this field.
        public var isFilterable: Bool { kind != .picture }

        /// The choices of an enumeration field, in the order a menu lists them and the column sorts them:
        /// the order the choices are declared in. `value` is what `number(_:)` returns.
        public var enumValues: [(value: Int, name: String)] {
            switch self {
            case .status: BrickLink.Status.allCases.enumerated().map { ($0.offset, $0.element.choiceName) }
            case .condition: BrickLink.Condition.allCases.enumerated().map { ($0.offset, $0.element.choiceName) }
            case .stockroom: BrickLink.Stockroom.allCases.enumerated().map { ($0.offset, $0.element.choiceName) }
            case .retain: [(0, String(localized: "No")), (1, String(localized: "Yes"))]
            default: []
            }
        }

        // MARK: Reading

        /// Number fields' values, and the `enumValues` value of enumeration fields. Values that only exist
        /// against a difference base (original and change columns) are `nil` without one.
        public func number(_ row: Inventory.Row) -> Double? {
            let lot = row.lot
            func ordinal<T: CaseIterable & Equatable>(_ value: T) -> Double? {
                T.allCases.firstIndex(of: value).map { Double(T.allCases.distance(from: T.allCases.startIndex, to: $0)) }
            }
            return switch self {
            case .index: Double(row.index + 1)
            case .status: ordinal(lot.status)
            case .condition: ordinal(lot.condition)
            case .stockroom: ordinal(lot.stockroom)
            case .retain: lot.retain ? 1 : 0
            case .yearReleased: lot.item?.yearReleased.map(Double.init)
            case .quantity: Double(lot.quantity)
            case .quantityOrig: row.base.map { Double($0.quantity) }
            case .quantityDiff: row.base.map { Double(lot.quantity - $0.quantity) }
            case .have: Double(lot.have)
            case .bulk: Double(lot.bulkQuantity)
            case .price: lot.price
            case .priceOrig: row.base?.price
            case .priceDiff: row.base.map { lot.price - $0.price }
            case .total: lot.total
            case .cost: lot.cost
            case .sale: Double(lot.sale)
            case .tierQ1: Double(lot.tierPrices[0].quantity)
            case .tierQ2: Double(lot.tierPrices[1].quantity)
            case .tierQ3: Double(lot.tierPrices[2].quantity)
            case .tierP1: lot.tierPrices[0].price
            case .tierP2: lot.tierPrices[1].price
            case .tierP3: lot.tierPrices[2].price
            case .lotID: lot.lotID == 0 ? nil : Double(lot.lotID)
            case .weight: lot.weight
            case .totalWeight: lot.totalWeight
            default: nil
            }
        }

        public func date(_ row: Inventory.Row) -> Date? {
            switch self {
            case .dateAdded: row.lot.dateAdded
            case .dateLastSold: row.lot.dateLastSold
            default: nil
            }
        }

        /// Text fields' values (what the filter searches and text edits change); `nil` for other kinds.
        public func text(_ row: Inventory.Row) -> String? {
            let lot = row.lot
            return switch self {
            case .itemID: lot.itemID
            case .description: lot.itemName
            case .alternateIDs: lot.item?.alternateIDs ?? ""
            case .itemType: lot.itemTypeName
            case .category: lot.categoryName
            case .color: lot.colorName
            case .reserved: lot.reserved
            case .remarks: lot.remarks
            case .comments: lot.comments
            case .marker: lot.markerText
            default: nil
            }
        }

        /// The value as plain text, for any field: what a cell shows without formatting of its own, and what
        /// "Filter by" and difference popovers quote. Empty when there's no value.
        public func displayText(_ row: Inventory.Row) -> String {
            switch kind {
            case .text:
                if self == .color, row.lot.colorChoice == .any { return String(localized: "Any Color") }
                return text(row) ?? ""
            case .enumeration:
                guard let value = number(row).map(Int.init), let name = enumValues.first(where: { $0.value == value })?.name else { return "" }
                if self == .condition, let completeness = row.lot.subCondition.choiceName {
                    return String(localized: "\(name), \(completeness)")
                }
                return name
            case .integer:
                return number(row).map { String(Int($0)) } ?? ""
            case .currency:
                return number(row).map { $0.formatted(.number.precision(.fractionLength(2 ... 3)).grouping(.never)) } ?? ""
            case .weight:
                return number(row).map { $0.formatted(.number.precision(.fractionLength(0 ... 2)).grouping(.never)) } ?? ""
            case .date:
                return date(row).map { $0.formatted(date: .abbreviated, time: .omitted) } ?? ""
            case .picture:
                return ""
            }
        }

        // MARK: Sorting

        /// Orders two rows by this field, ascending. Missing values (no date, no difference base, no text)
        /// go after present ones; rows that tie keep their inventory order.
        public func compare(_ a: Inventory.Row, _ b: Inventory.Row) -> ComparisonResult {
            let result = compareValues(a, b)
            if result != .orderedSame { return result }
            return a.index < b.index ? .orderedAscending : a.index > b.index ? .orderedDescending : .orderedSame
        }

        /// `compare` without the inventory-order tiebreak.
        func compareValues(_ a: Inventory.Row, _ b: Inventory.Row) -> ComparisonResult {
            switch self {
            case .picture, .itemID:
                // Items group by type (all parts, all sets, …), then by id read naturally.
                let typeA = a.lot.itemTypeID.map(String.init) ?? "", typeB = b.lot.itemTypeID.map(String.init) ?? ""
                if typeA != typeB { return Self.present(typeA, typeB) ?? (typeA < typeB ? .orderedAscending : .orderedDescending) }
                return Self.compareText(a.lot.itemID, b.lot.itemID)
            case .condition:
                let result = Self.ordered(number(a), number(b))
                if result != .orderedSame { return result }
                let x = BrickLink.SubCondition.allCases.firstIndex(of: a.lot.subCondition) ?? 0
                let y = BrickLink.SubCondition.allCases.firstIndex(of: b.lot.subCondition) ?? 0
                return Self.ordered(x, y)
            case .marker:
                let result = Self.compareText(a.lot.markerText, b.lot.markerText)
                if result != .orderedSame { return result }
                return Self.compareText(a.lot.markerColor?.hexString() ?? "", b.lot.markerColor?.hexString() ?? "")
            default:
                switch kind {
                case .text: return Self.compareText(text(a) ?? "", text(b) ?? "")
                case .date: return Self.ordered(date(a), date(b))
                case .enumeration, .integer, .currency, .weight: return Self.ordered(number(a), number(b))
                case .picture: return .orderedSame
                }
            }
        }

        /// Empty text last; otherwise as Finder sorts names.
        private static func compareText(_ a: String, _ b: String) -> ComparisonResult {
            present(a, b) ?? a.localizedStandardCompare(b)
        }

        /// The order when one of two texts is empty (it goes last); nil when both have text.
        private static func present(_ a: String, _ b: String) -> ComparisonResult? {
            switch (a.isEmpty, b.isEmpty) {
            case (true, true): .orderedSame
            case (true, false): .orderedDescending
            case (false, true): .orderedAscending
            case (false, false): nil
            }
        }

        /// Missing values last.
        private static func ordered<T: Comparable>(_ a: T?, _ b: T?) -> ComparisonResult {
            switch (a, b) {
            case (nil, nil): .orderedSame
            case (nil, _): .orderedDescending
            case (_, nil): .orderedAscending
            case let (x?, y?): x < y ? .orderedAscending : x > y ? .orderedDescending : .orderedSame
            }
        }

        // MARK: Writing

        /// Sets a number field (see `isEditable`). Whole-number fields round; change fields set the value they
        /// change relative to `base` (a lot without one changes from zero). Other fields are left alone.
        public func setNumber(_ value: Double, on lot: inout Lot, base: Lot?) {
            guard value.isFinite else { return }
            let whole = Int(exactly: value.rounded()) ?? (value < 0 ? Int.min : Int.max)
            switch self {
            case .quantity: lot.quantity = whole
            case .quantityDiff: lot.quantity = (base?.quantity ?? 0).addingReportingOverflow(whole).partialValue
            case .have: lot.have = whole
            case .bulk: lot.bulkQuantity = whole
            case .price: lot.price = value
            case .priceDiff: lot.price = (base?.price ?? 0) + value
            case .cost: lot.cost = value
            case .sale: lot.sale = whole
            case .tierQ1: lot.tierPrices[0].quantity = whole
            case .tierQ2: lot.tierPrices[1].quantity = whole
            case .tierQ3: lot.tierPrices[2].quantity = whole
            case .tierP1: lot.tierPrices[0].price = value
            case .tierP2: lot.tierPrices[1].price = value
            case .tierP3: lot.tierPrices[2].price = value
            case .weight: lot.customWeight = value
            case .totalWeight: lot.totalWeight = value
            default: break
            }
        }

        /// Sets an editable text field; other fields are left alone.
        public func setText(_ value: String, on lot: inout Lot) {
            switch self {
            case .reserved: lot.reserved = value
            case .remarks: lot.remarks = value
            case .comments: lot.comments = value
            case .marker: lot.markerText = value
            default: break
            }
        }
    }
}

// MARK: - Choice names

extension BrickLink.Status {
    var choiceName: String {
        switch self {
        case .include: String(localized: "Include")
        case .exclude: String(localized: "Exclude")
        case .extra: String(localized: "Extra")
        }
    }
}

extension BrickLink.Condition {
    var choiceName: String {
        switch self {
        case .new: String(localized: "New")
        case .used: String(localized: "Used")
        case .any: String(localized: "Any")
        }
    }
}

extension BrickLink.Stockroom {
    var choiceName: String {
        switch self {
        case .none: String(localized: "None")
        case .a: "A"
        case .b: "B"
        case .c: "C"
        }
    }
}

extension BrickLink.SubCondition {
    /// `nil` for `none`, which a condition doesn't mention.
    var choiceName: String? {
        switch self {
        case .none: nil
        case .complete: String(localized: "Complete")
        case .incomplete: String(localized: "Incomplete")
        case .sealed: String(localized: "Sealed")
        }
    }
}
