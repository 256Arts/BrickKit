import Foundation

extension BrickLink {
    public enum ItemOrder: String, CaseIterable, Hashable, Sendable {
        case id, name, yearReleased
    }

    /// A catalog browser query. Text terms all have to match the start of
    /// a word in the item id, name or alternate ids (`String.containsWordPrefix`): `"quoted phrases"`, `-excluded`, and a part color code also
    /// finds its item (in that color).
    public struct ItemQuery: Hashable, Sendable {
        public var text: String
        public var itemTypeIndex: Int?
        /// Matches the main and the additional categories of an item.
        public var categoryIndex: Int?
        /// Only items known in this color (colorless items only for "(Not Applicable)").
        public var colorIndex: Int?
        /// Only items released in or after this year; undated items are left out.
        public var minYear: Int?
        /// Only items last produced in or before this year; undated items are left out.
        public var maxYear: Int?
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
        /// Matching items in `order`, exact id and part color code matches first.
        public var items: [Item]
        /// The color of items found by their part color code, keyed by item index.
        public var pccColorIndexes: [Int: Int]
    }

    struct SearchTerm: Equatable {
        var text: [UInt8] // folded UTF-8
        var negated = false
    }

    /// An in-memory search index over the catalog: one folded "id name alternate-ids" string per item,
    /// plus part color codes. Building it takes a moment (do it off the main actor, once per catalog);
    /// searches scan it linearly, which takes a few milliseconds for the whole catalog.
    public final class CatalogIndex: Sendable {
        public let catalog: Catalog
        let text: [UInt8]
        let offsets: [UInt32]   // items.count + 1
        let idLengths: [UInt8]
        let nameLengths: [UInt16]
        /// Part color code → item index << 12 | color index.
        let pccs: [UInt32: UInt32]

        public init(catalog: Catalog) {
            let count = catalog.itemRecords.count
            var text: [UInt8] = [], offsets: [UInt32] = [], idLengths: [UInt8] = [], nameLengths: [UInt16] = []
            var pccs: [UInt32: UInt32] = [:]
            text.reserveCapacity(count * 48)
            offsets.reserveCapacity(count + 1)
            idLengths.reserveCapacity(count)
            nameLengths.reserveCapacity(count)
            for index in 0 ..< count {
                let item = Item(catalog: catalog, index: index)
                offsets.append(UInt32(text.count))
                let id = Self.fold(item.id), name = Self.fold(item.name)
                let idLength = min(id.count, 255), nameLength = min(name.count, Int(UInt16.max))
                text += id.prefix(idLength)
                text.append(0x20)
                text += name.prefix(nameLength)
                let alternates = item.alternateIDs
                if !alternates.isEmpty {
                    text.append(0x20)
                    text += Self.fold(alternates)
                }
                idLengths.append(UInt8(idLength))
                nameLengths.append(UInt16(nameLength))
                for pcc in item.pccs { pccs[pcc.code] = UInt32(index) << 12 | UInt32(pcc.colorIndex) }
            }
            offsets.append(UInt32(text.count))
            self.catalog = catalog
            self.text = text
            self.offsets = offsets
            self.idLengths = idLengths
            self.nameLengths = nameLengths
            self.pccs = pccs
        }

        /// The item and color for a part color code (the number printed on LEGO parts).
        public func partColorCode(_ code: UInt32) -> (item: Item, color: Color)? {
            guard let packed = pccs[code] else { return nil }
            return (catalog.items[Int(packed >> 12)], catalog.colors[Int(packed & 0xfff)])
        }

        /// The matching items, or `nil` if the task was cancelled while searching.
        public func search(_ query: ItemQuery) -> ItemSearchResult? {
            let terms = Self.parseTerms(query.text)
            // A number that's a part color code finds that item in that color, whatever its text says.
            var pccHits: [Int: Int] = [:]
            for term in terms where !term.negated {
                guard let code = term.number, let entry = pccs[code] else { continue }
                pccHits[Int(entry >> 12)] = Int(entry & 0xfff)
            }
            let years = YearWindow(query)
            let colorIsNotApplicable = query.colorIndex.map { catalog.colors[$0].id == 0 } ?? false
            let typeHasColors = catalog.itemTypes.map(\.hasColors)

            var matches: [Int32] = []
            var cancelled = false
            text.withUnsafeBufferPointer { buffer in
                let base = buffer.baseAddress!
                for index in 0 ..< catalog.itemRecords.count {
                    if index & 0x3fff == 0, Task.isCancelled { cancelled = true; return }
                    let record = catalog.itemRecords[index]
                    if let type = query.itemTypeIndex, Int(record.itemTypeIndex) != type { continue }
                    if let years, !years.admits(record) { continue }
                    if pccHits[index] == nil {
                        let start = Int(offsets[index]), length = Int(offsets[index + 1]) - start
                        var matched = true
                        for term in terms {
                            let found = term.text.withUnsafeBytes { t in
                                WordSearch.contains(base + start, length: length, term: t)
                            }
                            if found == term.negated { matched = false; break }
                        }
                        guard matched else { continue }
                    }
                    let item = Item(catalog: catalog, index: index)
                    if let category = query.categoryIndex, !item.categoryIndexes.contains(UInt16(category)) { continue }
                    if query.requiresInventory, item.consistsOf.isEmpty { continue }
                    if let color = query.colorIndex {
                        let hasColors = record.itemTypeIndex != ItemRecord.none8 && typeHasColors[Int(record.itemTypeIndex)]
                        if hasColors ? !item.knownColorIndexes.contains(UInt16(color)) : !colorIsNotApplicable { continue }
                    }
                    matches.append(Int32(index))
                }
            }
            if cancelled { return nil }

            sort(&matches, by: query.order)
            // Exact id and part color code matches first.
            let exactIDs = terms.filter { !$0.negated }.map(\.text)
            if !exactIDs.isEmpty || !pccHits.isEmpty {
                var first: [Int32] = [], rest: [Int32] = []
                for index in matches {
                    if pccHits[Int(index)] != nil || exactIDs.contains(where: { idEquals(Int(index), $0) }) {
                        first.append(index)
                    } else {
                        rest.append(index)
                    }
                }
                matches = first + rest
            }
            return ItemSearchResult(items: matches.map { Item(catalog: catalog, index: Int($0)) }, pccColorIndexes: pccHits)
        }

        private func idEquals(_ index: Int, _ term: [UInt8]) -> Bool {
            let start = Int(offsets[index]), length = Int(idLengths[index])
            return length == term.count && text[start ..< start + length].elementsEqual(term)
        }

        private func sort(_ matches: inout [Int32], by order: ItemOrder) {
            let records = catalog.itemRecords
            text.withUnsafeBufferPointer { buffer in
                let base = buffer.baseAddress!
                func id(_ i: Int) -> (UnsafePointer<UInt8>, Int) { (base + Int(offsets[i]), Int(idLengths[i])) }
                func name(_ i: Int) -> (UnsafePointer<UInt8>, Int) { (base + Int(offsets[i]) + Int(idLengths[i]) + 1, Int(nameLengths[i])) }
                func byID(_ a: Int, _ b: Int) -> Bool {
                    let c = naturalCompare(id(a), id(b))
                    return c != 0 ? c < 0 : records[a].itemTypeIndex < records[b].itemTypeIndex
                }
                switch order {
                case .id:
                    matches.sort { byID(Int($0), Int($1)) }
                case .name:
                    matches.sort { a, b in
                        let c = naturalCompare(name(Int(a)), name(Int(b)))
                        return c != 0 ? c < 0 : byID(Int(a), Int(b))
                    }
                case .yearReleased:
                    // Newest first; items without a year last.
                    matches.sort { a, b in
                        let ya = records[Int(a)].yearFrom, yb = records[Int(b)].yearFrom
                        return ya != yb ? ya > yb : byID(Int(a), Int(b))
                    }
                }
            }
        }

        // MARK: Text

        /// Lowercased and without diacritics, with an ASCII fast path (nearly all catalog names).
        static func fold(_ s: String) -> [UInt8] {
            var utf8 = Array(s.utf8)
            if utf8.allSatisfy({ $0 < 0x80 }) {
                for i in utf8.indices where (0x41 ... 0x5a).contains(utf8[i]) { utf8[i] |= 0x20 }
                return utf8
            }
            return Array(s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).utf8)
        }

        /// Splits search text into terms. Whitespace separates terms; a leading `-` negates one; `"…"` keeps
        /// its words together as one phrase (an unclosed quote runs to the end). A term that's a single
        /// character on its own is searched for as-is, so `-` and `"` can still be found.
        static func parseTerms(_ text: String) -> [SearchTerm] {
            var result: [SearchTerm] = []
            var rest = Substring(text)
            while let start = rest.firstIndex(where: { !$0.isWhitespace }) {
                rest = rest[start...]
                let tokenEnd = rest.firstIndex(where: \.isWhitespace) ?? rest.endIndex
                if rest.index(after: start) == tokenEnd {
                    result.append(SearchTerm(text: fold(String(rest[start])), negated: false))
                    rest = rest[tokenEnd...]
                    continue
                }
                let negated = rest.first == "-"
                if negated { rest = rest.dropFirst() }
                let body: Substring
                if rest.first == "\"" {
                    let inside = rest.dropFirst()
                    let close = inside.firstIndex(of: "\"") ?? inside.endIndex
                    body = inside[..<close]
                    rest = close == inside.endIndex ? inside[close...] : inside[inside.index(after: close)...]
                } else {
                    let end = rest.firstIndex(where: \.isWhitespace) ?? rest.endIndex
                    body = rest[..<end]
                    rest = rest[end...]
                }
                // Phrases are matched against single-spaced text, so collapse their whitespace.
                let words = body.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                let folded = fold(words)
                if !folded.isEmpty { result.append(SearchTerm(text: folded, negated: negated)) }
            }
            return result
        }
    }
}

/// Orders two byte strings so that runs of digits compare by their numeric value (`2` < `10`,
/// `3001` < `3001a` < `3002` < `30010`); everything else compares bytewise. Returns <0, 0 or >0.
func naturalCompare(_ a: (UnsafePointer<UInt8>, Int), _ b: (UnsafePointer<UInt8>, Int)) -> Int {
    let (lhs, lhsCount) = a, (rhs, rhsCount) = b
    func digit(_ byte: UInt8) -> Bool { byte >= 0x30 && byte <= 0x39 }
    var i = 0, j = 0
    var zerosTieBreak = 0 // equal numbers written with different leading zeros: fewer zeros first
    while i < lhsCount, j < rhsCount {
        let x = lhs[i], y = rhs[j]
        guard digit(x), digit(y) else {
            if x != y { return x < y ? -1 : 1 }
            i += 1; j += 1
            continue
        }
        let lhsRun = i, rhsRun = j
        while i < lhsCount, lhs[i] == 0x30 { i += 1 }
        while j < rhsCount, rhs[j] == 0x30 { j += 1 }
        let lhsDigits = i, rhsDigits = j
        while i < lhsCount, digit(lhs[i]) { i += 1 }
        while j < rhsCount, digit(rhs[j]) { j += 1 }
        let lhsLength = i - lhsDigits, rhsLength = j - rhsDigits
        if lhsLength != rhsLength { return lhsLength < rhsLength ? -1 : 1 }
        for k in 0 ..< lhsLength where lhs[lhsDigits + k] != rhs[rhsDigits + k] {
            return lhs[lhsDigits + k] < rhs[rhsDigits + k] ? -1 : 1
        }
        if zerosTieBreak == 0 { zerosTieBreak = (lhsDigits - lhsRun) - (rhsDigits - rhsRun) }
    }
    let lhsLeft = lhsCount - i, rhsLeft = rhsCount - j
    if lhsLeft != rhsLeft { return lhsLeft < rhsLeft ? -1 : 1 }
    return zerosTieBreak.signum()
}

/// The `minYear`/`maxYear` part of a query: an item passes when its whole production run lies inside.
private struct YearWindow {
    let earliest: Int, latest: Int

    init?(_ query: BrickLink.ItemQuery) {
        guard query.minYear != nil || query.maxYear != nil else { return nil }
        earliest = query.minYear ?? .min
        latest = query.maxYear ?? .max
    }

    func admits(_ record: BrickLink.ItemRecord) -> Bool {
        guard record.yearFrom != 0 else { return false } // undated items never pass a year filter
        let first = 1900 + Int(record.yearFrom)
        let last = record.yearTo == 0 ? first : 1900 + Int(record.yearTo)
        return first >= earliest && last <= latest
    }
}

extension BrickLink.SearchTerm {
    /// The term as a positive integer, for part color code lookups.
    var number: UInt32? {
        guard !negated, !text.isEmpty, text.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else { return nil }
        return UInt32(String(decoding: text, as: UTF8.self)).flatMap { $0 == 0 ? nil : $0 }
    }
}

// MARK: - Colors

extension BrickLink {
    public enum ColorOrder: String, CaseIterable, Hashable, Sendable {
        case name, hue, popularity
    }
}

extension BrickLink.Item {
    /// The color a lot of this item gets for `preferred`: "(Not Applicable)" for colorless item
    /// types, else `preferred`, falling back to the default color when `preferred` is colorless.
    public func lotColor(preferring preferred: BrickLink.Color?) -> BrickLink.Color? {
        guard itemType?.hasColors == true else { return catalog.color(id: 0) }
        if let preferred, preferred.id != 0 { return preferred }
        return defaultColor ?? knownColors.first ?? preferred
    }
}

extension BrickLink.Color {
    /// HSV hue (0…360, -1 for grays), saturation and value (0…1).
    public var hsv: (hue: Double, saturation: Double, value: Double) {
        guard let rgb else { return (-1, 0, 0) }
        let r = Double(rgb.red) / 255, g = Double(rgb.green) / 255, b = Double(rgb.blue) / 255
        let maximum = max(r, g, b), minimum = min(r, g, b), delta = maximum - minimum
        guard delta > 0 else { return (-1, 0, maximum) }
        var hue: Double
        if maximum == r { hue = (g - b) / delta } else if maximum == g { hue = 2 + (b - r) / delta } else { hue = 4 + (r - g) / delta }
        hue *= 60
        if hue < 0 { hue += 360 }
        return (hue, delta / maximum, maximum)
    }
}

extension Sequence<BrickLink.Color> {
    /// Sorted for a color picker: by name, by hue (then saturation, then value), or most popular first.
    public func sorted(by order: BrickLink.ColorOrder) -> [BrickLink.Color] {
        switch order {
        case .name:
            return sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .hue:
            return map { ($0, $0.hsv) }.sorted { a, b in
                if a.1.hue != b.1.hue { return a.1.hue < b.1.hue }
                if a.1.saturation != b.1.saturation { return a.1.saturation < b.1.saturation }
                return a.1.value < b.1.value
            }.map(\.0)
        case .popularity:
            return sorted { $0.popularity != $1.popularity ? $0.popularity > $1.popularity : $0.name < $1.name }
        }
    }
}
