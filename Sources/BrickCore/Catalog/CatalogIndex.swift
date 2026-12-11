import Foundation

extension BrickLink {
    /// How catalog search results are listed.
    public enum ItemOrder: String, CaseIterable, Hashable, Sendable {
        /// By item id, numbers in ids compared as numbers ("3001" before "30010").
        case id
        case name
        /// Oldest first; undated items last.
        case yearReleased
    }

    /// A catalog browser search: the typed `text` (a `SearchQuery`) plus the browser's own filters.
    ///
    /// Text terms match from the start of a word (`String.containsWordPrefix`) in the item's id, name or
    /// alternate ids; `"phrases"` and `-exclusions` work as everywhere. A number that is a part color code
    /// (element id) also finds its item, in that color. Fields: `id:`, `name:` (only that part of the text,
    /// `id=3001` for the exact id) and `year:` (year released: `year:1990`, `year:1990-1995`, `year>=2010`).
    public struct ItemQuery: Hashable, Sendable {
        public var text: String
        public var itemTypeIndex: Int?
        /// Matches an item's main category and its additional ones.
        public var categoryIndex: Int?
        /// Only items known in this color; "(Not Applicable)" (id 0) means items without colors.
        public var colorIndex: Int?
        /// Only items released in or after this year (undated items are left out).
        public var minYear: Int?
        /// Only items released in or before this year (undated items are left out).
        public var maxYear: Int?
        /// Only items that have an inventory (sets, minifigures with parts, …).
        public var requiresInventory: Bool
        public var order: ItemOrder

        public init(text: String = "", itemTypeIndex: Int? = nil, categoryIndex: Int? = nil, colorIndex: Int? = nil,
                    minYear: Int? = nil, maxYear: Int? = nil, requiresInventory: Bool = false, order: ItemOrder = .id) {
            self.text = text
            self.itemTypeIndex = itemTypeIndex
            self.categoryIndex = categoryIndex
            self.colorIndex = colorIndex
            self.minYear = minYear
            self.maxYear = maxYear
            self.requiresInventory = requiresInventory
            self.order = order
        }
    }

    public struct ItemSearchResult: Sendable {
        /// The matches in the query's order, with items whose id is a typed term (or that a part color code
        /// found) ahead of the rest.
        public var items: [Item]
        /// For items a part color code found: that code's color index, by item index.
        public var pccColorIndexes: [Int: Int]
    }

    /// The catalog prepared for searching. Every item's id, name and alternate ids are folded (lowercase,
    /// no accents) into one byte buffer that searches scan, and part color codes are indexed. Build it once
    /// per catalog, off the main actor; a search over the whole catalog then takes milliseconds.
    public final class CatalogIndex: Sendable {
        public let catalog: Catalog
        public let partColorCodes: PartColorCodes

        /// Item i's folded text is `text[entries[i].start...]`: id, space, name, space, alternate ids.
        private let text: [UInt8]
        private let entries: [Entry]

        fileprivate struct Entry {
            var start: UInt32
            var idLength: UInt16
            var nameLength: UInt16
            var length: UInt32
        }

        public init(catalog: Catalog) {
            self.catalog = catalog
            partColorCodes = PartColorCodes(catalog: catalog)
            var text: [UInt8] = []
            var entries: [Entry] = []
            entries.reserveCapacity(catalog.items.count)
            for item in catalog.items {
                let start = text.count
                let id = SearchText.fold(item.id), name = SearchText.fold(item.name)
                text += id
                text.append(0x20)
                text += name
                let alternates = item.alternateIDs
                if !alternates.isEmpty {
                    text.append(0x20)
                    text += SearchText.fold(alternates)
                }
                entries.append(Entry(start: UInt32(start), idLength: UInt16(clamping: id.count),
                                     nameLength: UInt16(clamping: name.count), length: UInt32(text.count - start)))
            }
            self.text = text
            self.entries = entries
        }

        /// The item and color a part color code names.
        public func partColorCode(_ code: UInt32) -> (item: Item, color: Color)? { partColorCodes[code] }

        /// The items matching `query`; `nil` if the calling task was cancelled first.
        public func search(_ query: ItemQuery) -> ItemSearchResult? {
            let search = PreparedSearch(query, codes: partColorCodes, colors: catalog.colors)
            let items = catalog.items
            var matches: [Int32] = []
            var pccColors: [Int: Int] = [:]
            var preferred = Set<Int32>()

            let found: Bool = text.withUnsafeBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return true }
                for index in items.indices {
                    if index & 1023 == 0, Task.isCancelled { return false }
                    let item = items[index]
                    guard search.attributesMatch(item) else { continue }
                    let entry = entries[index]
                    let fields = ItemText(base: base + Int(entry.start), entry: entry)
                    guard let outcome = search.textMatch(fields, itemIndex: index) else { continue }
                    matches.append(Int32(index))
                    if let color = outcome.pccColorIndex { pccColors[index] = color }
                    if outcome.isPreferred { preferred.insert(Int32(index)) }
                }
                return true
            }
            guard found, !Task.isCancelled else { return nil }

            sort(&matches, by: query.order)
            if !preferred.isEmpty {
                matches = matches.filter { preferred.contains($0) } + matches.filter { !preferred.contains($0) }
            }
            return ItemSearchResult(items: matches.map { Item(catalog: catalog, index: Int($0)) }, pccColorIndexes: pccColors)
        }

        private func sort(_ matches: inout [Int32], by order: ItemOrder) {
            text.withUnsafeBufferPointer { buffer in
                guard let base = buffer.baseAddress else { return }
                func id(_ i: Int32) -> UnsafeBufferPointer<UInt8> {
                    let e = entries[Int(i)]
                    return UnsafeBufferPointer(start: base + Int(e.start), count: Int(e.idLength))
                }
                func name(_ i: Int32) -> UnsafeBufferPointer<UInt8> {
                    let e = entries[Int(i)]
                    return UnsafeBufferPointer(start: base + Int(e.start) + Int(e.idLength) + 1, count: Int(e.nameLength))
                }
                func byID(_ a: Int32, _ b: Int32) -> Bool {
                    let c = naturalCompare(id(a), id(b))
                    return c != 0 ? c < 0 : a < b
                }
                switch order {
                case .id:
                    matches.sort(by: byID)
                case .name:
                    matches.sort { a, b in
                        let c = naturalCompare(name(a), name(b))
                        return c != 0 ? c < 0 : byID(a, b)
                    }
                case .yearReleased:
                    let years = catalog.items
                    matches.sort { a, b in
                        let x = years[Int(a)].yearReleased ?? .max, y = years[Int(b)].yearReleased ?? .max
                        return x != y ? x < y : byID(a, b)
                    }
                }
            }
        }

        /// One item's folded text, split into its parts.
        fileprivate struct ItemText {
            let all: UnsafeBufferPointer<UInt8>
            let id: UnsafeBufferPointer<UInt8>
            let name: UnsafeBufferPointer<UInt8>

            init(base: UnsafePointer<UInt8>, entry: Entry) {
                all = UnsafeBufferPointer(start: base, count: Int(entry.length))
                id = UnsafeBufferPointer(start: base, count: Int(entry.idLength))
                name = UnsafeBufferPointer(start: base + Int(entry.idLength) + 1, count: Int(entry.nameLength))
            }
        }
    }
}

// MARK: - Matching

/// The fields catalog search text can name.
private enum CatalogField: Hashable, Sendable {
    case id, name, year

    init?(_ name: String) {
        switch BrickLink.SearchQuery.normalizedName(name) {
        case "id", "itemid", "number", "no": self = .id
        case "name", "description": self = .name
        case "year", "yearreleased", "released": self = .year
        default: return nil
        }
    }
}

/// An `ItemQuery` turned into folded terms and resolved part color codes, ready to test items with.
private struct PreparedSearch {
    struct TextTerm {
        var bytes: [UInt8]
        var part: CatalogField?
        var isExact: Bool
        var isExcluded: Bool
        /// Item index → color index, for a number that is a part color code.
        var pccs: [Int: Int]
    }

    var terms: [TextTerm] = []
    var years: [(relation: BrickLink.SearchQuery.Relation, range: ClosedRange<Int>, isExcluded: Bool)] = []
    let query: BrickLink.ItemQuery
    let colorIsNotApplicable: Bool

    init(_ query: BrickLink.ItemQuery, codes: BrickLink.PartColorCodes, colors: [BrickLink.Color]) {
        self.query = query
        colorIsNotApplicable = query.colorIndex.map { colors.indices.contains($0) && colors[$0].id == 0 } ?? false
        for term in BrickLink.SearchQuery(query.text).terms(fields: CatalogField.init) {
            switch term.field {
            case .year:
                if let range = Self.years(term.value) { years.append((term.relation, range, term.isExcluded)) }
            case let part:
                // Comparisons only mean something for years.
                guard !term.relation.isComparison else { continue }
                let bytes = SearchText.fold(term.value)
                guard !bytes.isEmpty else { continue }
                var pccs: [Int: Int] = [:]
                if part == nil, !term.isExcluded, let code = UInt32(term.value), code > 0 {
                    for entry in codes.entries(code) where pccs[entry.itemIndex] == nil { pccs[entry.itemIndex] = entry.colorIndex }
                }
                terms.append(TextTerm(bytes: bytes, part: part, isExact: term.relation == .equals,
                                      isExcluded: term.isExcluded, pccs: pccs))
            }
        }
    }

    /// "1990", or a range: "1990-1995", "1990..1995", "1990…1995".
    static func years(_ text: String) -> ClosedRange<Int>? {
        if let year = Int(text) { return year ... year }
        for separator in ["...", "..", "…", "–", "-"] {
            let parts = text.components(separatedBy: separator)
            if parts.count == 2, let low = Int(parts[0]), let high = Int(parts[1]) { return min(low, high) ... max(low, high) }
        }
        return nil
    }

    /// The browser's filters and the year terms: everything but the text.
    func attributesMatch(_ item: BrickLink.Item) -> Bool {
        if let type = query.itemTypeIndex, item.itemTypeIndex != type { return false }
        if query.requiresInventory, !item.hasInventory { return false }
        let year = item.yearReleased
        if let min = query.minYear, (year ?? .min) < min { return false }
        if let max = query.maxYear, (year ?? .max) > max { return false }
        for term in years {
            let holds: Bool = if let year {
                switch term.relation {
                case .matches, .equals: term.range.contains(year)
                case .less: year < term.range.lowerBound
                case .lessOrEqual: year <= term.range.upperBound
                case .greater: year > term.range.upperBound
                case .greaterOrEqual: year >= term.range.lowerBound
                }
            } else { false }
            if holds == term.isExcluded { return false }
        }
        if let category = query.categoryIndex, !item.categoryIndexes.contains(UInt16(clamping: category)) { return false }
        if let color = query.colorIndex {
            if colorIsNotApplicable {
                if item.itemType?.hasColors == true { return false }
            } else if !item.knownColorIndexes.contains(UInt16(clamping: color)) {
                return false
            }
        }
        return true
    }

    /// Whether the text terms all hold for an item; nil if not.
    func textMatch(_ text: BrickLink.CatalogIndex.ItemText, itemIndex: Int) -> (isPreferred: Bool, pccColorIndex: Int?)? {
        var isPreferred = false
        var pccColor: Int?
        for term in terms {
            let haystack = switch term.part {
            case .id: text.id
            case .name: text.name
            default: text.all
            }
            var found = term.bytes.withUnsafeBytes { bytes in
                term.isExact ? haystack.elementsEqual(bytes) : WordSearch.contains(haystack.baseAddress!, length: haystack.count, term: bytes)
            }
            if !term.isExcluded {
                if let color = term.pccs[itemIndex] {
                    found = true
                    pccColor = color
                    isPreferred = true
                } else if found, term.part != .name, text.id.elementsEqual(term.bytes) {
                    isPreferred = true
                }
            }
            if found == term.isExcluded { return nil }
        }
        return (isPreferred, pccColor)
    }
}

// MARK: - Text

/// Search text in the form the index holds: lowercase, without accents, runs of spaces as one, as UTF-8.
enum SearchText {
    static func fold(_ string: String) -> [UInt8] {
        let utf8 = string.utf8
        if utf8.allSatisfy({ $0 < 0x80 }) {
            var result: [UInt8] = []
            result.reserveCapacity(utf8.count)
            for byte in utf8 {
                if byte == 0x20 || byte == 0x09 || byte == 0x0a || byte == 0x0d {
                    if let last = result.last, last != 0x20 { result.append(0x20) }
                } else {
                    result.append(byte >= 0x41 && byte <= 0x5a ? byte + 0x20 : byte)
                }
            }
            if result.last == 0x20 { result.removeLast() }
            return result
        }
        let folded = string.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        return Array(folded.split(whereSeparator: \.isWhitespace).joined(separator: " ").utf8)
    }
}

/// Orders byte strings the way people read ids: runs of digits compare as numbers ("2" < "10" < "3001" <
/// "30010"), everything else byte by byte. Equal numbers with more leading zeros come later ("7" < "007").
/// Negative, zero or positive, like `strcmp`.
func naturalCompare(_ a: UnsafeBufferPointer<UInt8>, _ b: UnsafeBufferPointer<UInt8>) -> Int {
    func isDigit(_ c: UInt8) -> Bool { c >= 0x30 && c <= 0x39 }
    var i = 0, j = 0
    var zeroBias = 0
    while i < a.count, j < b.count {
        let x = a[i], y = b[j]
        if isDigit(x), isDigit(y) {
            var zerosA = 0, zerosB = 0
            while i < a.count, a[i] == 0x30, i + 1 < a.count, isDigit(a[i + 1]) { i += 1; zerosA += 1 }
            while j < b.count, b[j] == 0x30, j + 1 < b.count, isDigit(b[j + 1]) { j += 1; zerosB += 1 }
            var endA = i, endB = j
            while endA < a.count, isDigit(a[endA]) { endA += 1 }
            while endB < b.count, isDigit(b[endB]) { endB += 1 }
            let lengthA = endA - i, lengthB = endB - j
            if lengthA != lengthB { return lengthA - lengthB }
            while i < endA {
                if a[i] != b[j] { return Int(a[i]) - Int(b[j]) }
                i += 1
                j += 1
            }
            if zeroBias == 0 { zeroBias = zerosA - zerosB }
            continue
        }
        if x != y { return Int(x) - Int(y) }
        i += 1
        j += 1
    }
    let remaining = (a.count - i) - (b.count - j)
    return remaining != 0 ? remaining : zeroBias
}
