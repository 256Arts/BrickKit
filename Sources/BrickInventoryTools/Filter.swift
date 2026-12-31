import BrickCore
import Foundation

extension BrickLink {
    /// One term of the lot filter: a `SearchQuery` term whose field is a lot-table column.
    ///
    /// Plain text (`field == nil`) matches from the start of a word in the item id, name, alternate ids, color,
    /// remarks or comments. With a field, the column's kind decides: text contains (`:`) or is (`=`) the value;
    /// choices match by name (`status:extra`; `:` also takes the start of a name); numbers compare
    /// (`qty>5`, `price<=0.25`); dates take a day, month or year (`added:2026-12`, `sold<2026`). `-` excludes.
    /// Lots have to match every filter.
    public typealias Filter = SearchQuery.Term<LotField>
}

extension BrickLink.SearchQuery.Term where Field == BrickLink.LotField {
    /// The columns plain text searches.
    public static var textFields: [BrickLink.LotField] { [.itemID, .description, .alternateIDs, .color, .remarks, .comments] }

    /// The filters in typed text. Field names are a column's `shorthandName`, its title without spaces
    /// ("itemid", "tier1price"), or a short alias ("qty", "id", "name", "year"); others stay plain text.
    public static func parse(_ text: String) -> [Self] {
        BrickLink.SearchQuery(text).terms(fields: field(named:))
    }

    /// Whether a row passes every filter.
    public static func matches(_ filters: [Self], _ row: BrickLink.Inventory.Row) -> Bool {
        LotFilterMatcher(filters).matches(row)
    }

    /// Whether a row passes this filter.
    public func matches(_ row: BrickLink.Inventory.Row) -> Bool {
        LotFilterMatcher([self]).matches(row)
    }

    /// The filter as a token shows it: "brick", "Color: Blue", "Status is Extra", "Quantity ≥ 5", "Not Color: Red".
    public var label: String {
        let text: String
        if let field {
            switch relation {
            case .matches: text = "\(field.title): \(value)"
            case .equals: text = String(localized: "\(field.title) is \(value)")
            case .less: text = "\(field.title) < \(value)"
            case .lessOrEqual: text = "\(field.title) ≤ \(value)"
            case .greater: text = "\(field.title) > \(value)"
            case .greaterOrEqual: text = "\(field.title) ≥ \(value)"
            }
        } else {
            text = value
        }
        return isExcluded ? String(localized: "Not \(text)") : text
    }

    /// The filter as it would be typed; `parse` reads it back.
    public var queryText: String {
        let prefix = isExcluded ? "-" : ""
        guard let field else { return prefix + BrickLink.SearchQuery.quoted(value) }
        return prefix + Self.shorthandName(field) + relation.rawValue + BrickLink.SearchQuery.quoted(value)
    }

    /// The name a column is typed as in `field:value`: its key, lowercased.
    public static func shorthandName(_ field: BrickLink.LotField) -> String { field.key.lowercased() }

    /// Filterable columns whose title or shorthand name starts with `prefix`, in column order (for completing
    /// a typed field name). None for an empty prefix.
    public static func fieldSuggestions(for prefix: String) -> [BrickLink.LotField] {
        let lowered = prefix.lowercased(), squashed = BrickLink.SearchQuery.normalizedName(prefix)
        guard !squashed.isEmpty else { return [] }
        return BrickLink.LotField.allCases.filter {
            $0.isFilterable && ($0.title.lowercased().hasPrefix(lowered) || shorthandName($0).hasPrefix(squashed)
                || BrickLink.SearchQuery.normalizedName($0.title).hasPrefix(squashed))
        }
    }

    static func field(named name: String) -> BrickLink.LotField? {
        let squashed = BrickLink.SearchQuery.normalizedName(name)
        if let alias = lotFieldAliases[squashed] { return alias }
        return BrickLink.LotField.allCases.first {
            $0.isFilterable && (shorthandName($0) == squashed || BrickLink.SearchQuery.normalizedName($0.title) == squashed)
        }
    }
}

private let lotFieldAliases: [String: BrickLink.LotField] = [
    "qty": .quantity, "id": .itemID, "item": .itemID, "name": .description, "colour": .color, "type": .itemType,
    "year": .yearReleased, "added": .dateAdded, "sold": .dateLastSold, "notes": .remarks,
]

// MARK: - Matching

/// Filters prepared for testing many rows: values are parsed once.
struct LotFilterMatcher {
    private let tests: [(BrickLink.Inventory.Row) -> Bool]

    init(_ filters: [BrickLink.Filter]) {
        tests = filters.map { filter in
            let test = Self.test(for: filter)
            return filter.isExcluded ? { !test($0) } : test
        }
    }

    func matches(_ row: BrickLink.Inventory.Row) -> Bool {
        tests.allSatisfy { $0(row) }
    }

    private static func test(for filter: BrickLink.Filter) -> (BrickLink.Inventory.Row) -> Bool {
        let value = filter.value, relation = filter.relation
        guard let field = filter.field else {
            let fields = BrickLink.Filter.textFields
            return { row in fields.contains { ($0.text(row) ?? "").containsWordPrefix(value) } }
        }
        switch field.kind {
        case .text:
            if value.isEmpty {
                // `remarks:""`: the field is empty. Comparing with nothing doesn't filter.
                return relation.isComparison ? { _ in true } : { (field.text($0) ?? "").isEmpty }
            }
            switch relation {
            case .matches:
                return { (field.text($0) ?? "").containsWordPrefix(value) }
            case .equals:
                return { (field.text($0) ?? "").compare(value, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
            default:
                return { row in
                    let order = (field.text(row) ?? "").localizedStandardCompare(value)
                    return relation.holds(order.rawValue, 0)
                }
            }
        case .enumeration:
            let choices = field.enumValues
            let named = choices.filter { choice in
                let name = choice.name
                if relation == .matches {
                    return name.range(of: value, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil
                }
                return name.compare(value, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
            }
            if relation.isComparison {
                guard let target = named.first?.value else { return { _ in false } }
                return { row in field.number(row).map { relation.holds(Int($0), target) } ?? false }
            }
            let values = Set(named.map(\.value))
            return { row in field.number(row).map { values.contains(Int($0)) } ?? false }
        case .integer, .currency, .weight:
            guard let target = number(value) else { return { _ in false } }
            return { row in
                guard let number = field.number(row) else { return false }
                return relation.isComparison ? relation.holds(number, target) : fuzzyEqual(number, target)
            }
        case .date:
            guard let period = period(value) else { return { _ in false } }
            return { row in
                guard let date = field.date(row) else { return false }
                return switch relation {
                case .matches, .equals: period.start <= date && date < period.end
                case .less: date < period.start
                case .lessOrEqual: date < period.end
                case .greater: date >= period.end
                case .greaterOrEqual: date >= period.start
                }
            }
        case .picture:
            return { _ in true }
        }
    }

    /// A typed number: in the current locale, or with a period for decimals. A leading currency sign is ignored.
    static func number(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "$€£¥")))
        if let value = Double(trimmed), value.isFinite { return value }
        if let value = try? Double(trimmed, format: .number), value.isFinite { return value }
        return nil
    }

    /// A typed day, month or year ("2026-12-10", "2026-12", "2026") as the span of time it covers.
    static func period(_ text: String) -> DateInterval? {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false).map { Int($0) }
        guard (1 ... 3).contains(parts.count), !parts.contains(nil) else { return nil }
        let numbers = parts.compactMap(\.self)
        var components = DateComponents(year: numbers[0], month: numbers.count > 1 ? numbers[1] : 1, day: numbers.count > 2 ? numbers[2] : 1)
        let calendar = Calendar.current
        guard components.isValidDate(in: calendar), let start = calendar.date(from: components) else { return nil }
        components = DateComponents()
        switch numbers.count {
        case 1: components.year = 1
        case 2: components.month = 1
        default: components.day = 1
        }
        guard let end = calendar.date(byAdding: components, to: start) else { return nil }
        return DateInterval(start: start, end: end)
    }
}
