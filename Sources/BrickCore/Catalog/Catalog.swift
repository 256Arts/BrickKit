import Foundation
import Synchronization

extension BrickLink {
    public enum CatalogError: Error, CustomStringConvertible {
        case cannotOpen(URL, errno: Int32)
        case wrongMagic
        case unsupportedVersion(UInt32)
        case corrupt(String)
        case missingSections([String])
        case unsorted(String)
        case download(String)

        public var description: String {
            switch self {
            case let .cannotOpen(url, e): "Could not open \(url.path(percentEncoded: false)): \(String(cString: strerror(e)))"
            case .wrongMagic: "Not a catalog file (wrong magic)"
            case let .unsupportedVersion(v): "Unsupported catalog version: expected \(Catalog.version), got \(v)"
            case let .corrupt(why): "Corrupt catalog: \(why)"
            case let .missingSections(s): "Catalog sections missing: \(s.joined(separator: ", "))"
            case let .unsorted(why): "Catalog items must be sorted by item type code, then id: \(why)"
            case let .download(why): "Catalog download failed: \(why)"
            }
        }
    }

    /// The BrickLink catalog, read from a BKCT file (`CatalogWriter` writes them; see `Catalog.md`).
    ///
    /// The file stays memory-mapped: colors, categories, item types, changelogs and relationships are decoded
    /// up front, while items are fixed-size records read in place, with names and lists decoded on access.
    public final class Catalog: Sendable {
        public static let version: UInt32 = 2
        /// `catalog-v2.bkct`
        public static let fileName = "catalog-v\(version).bkct"

        public let generationDate: Date
        public let colors: [Color]
        /// Extra colors only known to LDraw (no BrickLink id).
        public let ldrawExtraColors: [Color]
        public let categories: [Category]
        public let itemTypes: [ItemType]
        public let itemChangelog: [ItemChangeLogEntry]
        public let colorChangelog: [ColorChangeLogEntry]
        public let latestChangelogID: UInt32
        public let relationships: [Relationship]
        public let relationshipMatches: [RelationshipMatch]
        /// Active BrickLink API workarounds.
        public let xmlWorkarounds: XMLWorkarounds

        let file: MappedFile
        let itemRecords: PackedArray<ItemRecord>
        private let ldrawPartSection: CatalogReader?
        private let overlay = Mutex<Catalog?>(nil)

        /// Items this device fetched from BrickLink (`CatalogSupplement`), looked up after the file's own items.
        /// Its indexes are its own, so supplement items keep their own `catalog`.
        public var supplement: Catalog? { overlay.withLock { $0 } }
        func setSupplement(_ catalog: Catalog?) { overlay.withLock { $0 = catalog } }

        public var items: Items { Items(catalog: self) }

        /// Reads (and validates) a catalog file.
        public init(contentsOf url: URL) throws {
            let file = try MappedFile(url: url)
            file.advise(MADV_SEQUENTIAL) // the initial parse is one pass
            var r = CatalogReader(file: file, position: 0, limit: file.count)
            guard try r.read(UInt32.self) == CatalogWriter.magic else { throw CatalogError.wrongMagic }
            let version = try r.read(UInt32.self)
            guard version == Self.version else { throw CatalogError.unsupportedVersion(version) }
            let sectionCount = Int(try r.read(UInt32.self))
            _ = try r.read(UInt32.self) // reserved
            guard sectionCount <= 64 else { throw CatalogError.corrupt("\(sectionCount) sections") }
            var sections: [UInt32: (offset: Int, size: Int)] = [:]
            for _ in 0 ..< sectionCount {
                let tag = try r.read(UInt32.self), offset = Int(try r.read(UInt32.self)), size = Int(try r.read(UInt32.self))
                guard offset + size <= file.count else { throw CatalogError.corrupt("section \(CatalogWriter.tagName(tag)) out of bounds") }
                sections[tag] = (offset, size)
            }
            let required: [CatalogWriter.Section] = [.meta, .colors, .categories, .itemTypes, .itemChangelog, .colorChangelog,
                                                     .relationships, .relationshipMatches, .items]
            let missing = required.filter { sections[$0.tagValue] == nil }
            guard missing.isEmpty else { throw CatalogError.missingSections(missing.map { CatalogWriter.tagName($0.tagValue) }) }

            func reader(_ section: CatalogWriter.Section) -> CatalogReader? {
                sections[section.tagValue].map { CatalogReader(file: file, position: $0.offset, limit: $0.offset + $0.size) }
            }
            func list<T>(_ section: CatalogWriter.Section, max: Int, _ element: (inout CatalogReader, Int) throws -> T) throws -> [T] {
                guard var r = reader(section) else { return [] }
                let n = Int(try r.read(UInt32.self))
                guard n <= max else { throw CatalogError.corrupt("\(CatalogWriter.tagName(section.tagValue)) count \(n)") }
                return try (0 ..< n).map { try element(&r, $0) }
            }

            var meta = reader(.meta)!
            generationDate = Date(timeIntervalSince1970: Double(bitPattern: try meta.read(UInt64.self)))
            latestChangelogID = try meta.read(UInt32.self)
            xmlWorkarounds = XMLWorkarounds(rawValue: try meta.read(UInt32.self))

            colors = try list(.colors, max: 10_000) { r, i in try r.color(index: i) }
            ldrawExtraColors = try list(.ldrawColors, max: 10_000) { r, i in try r.color(index: i) }
            categories = try list(.categories, max: 100_000) { r, i in
                Category(index: i, id: try r.read(), name: try r.string(), rawYearFrom: try r.read(), rawYearTo: try r.read(),
                         rawYearRecency: try r.read(), inventoryMask: try r.read())
            }
            itemTypes = try list(.itemTypes, max: 64) { r, i in
                let code: UInt8 = try r.read(), name = try r.string(), flags: UInt8 = try r.read()
                let cats = try (0 ..< Int(try r.read(UInt32.self))).map { _ in try r.read(UInt16.self) }
                return ItemType(index: i, code: code, name: name, hasInventories: flags & 1 != 0, hasColors: flags & 2 != 0,
                                hasWeight: flags & 4 != 0, hasSubConditions: flags & 8 != 0, categoryIndexes: cats)
            }
            itemChangelog = try list(.itemChangelog, max: 10_000_000) { r, _ in
                ItemChangeLogEntry(id: try r.read(), julianDay: try r.read(), fromItemTypeAndID: try r.string(), toItemTypeAndID: try r.string())
            }
            colorChangelog = try list(.colorChangelog, max: 1_000_000) { r, _ in
                ColorChangeLogEntry(id: try r.read(), julianDay: try r.read(), fromColorID: try r.read(), toColorID: try r.read())
            }
            relationships = try list(.relationships, max: 100_000) { r, _ in
                Relationship(id: try r.read(), name: try r.string(), count: try r.read())
            }
            relationshipMatches = try list(.relationshipMatches, max: 10_000_000) { r, _ in
                let id: UInt32 = try r.read(), relationship: UInt32 = try r.read(), offset = Int(try r.read(UInt32.self))
                return RelationshipMatch(id: id, relationshipID: relationship, itemIndexes: try r.array(at: offset, elementSize: 4))
            }
            var items = reader(.items)!
            let itemCount = Int(try items.read(UInt32.self))
            guard 4 + itemCount * ItemRecord._packedSize <= items.limit - sections[CatalogWriter.Section.items.tagValue]!.offset else {
                throw CatalogError.corrupt("item records out of bounds")
            }
            itemRecords = PackedArray(file: file, prefixOffset: items.position - 4, count: itemCount)
            self.file = file
            ldrawPartSection = reader(.ldrawParts)

            try validate()
            file.advise(MADV_RANDOM) // lazy access from now on
        }

        // MARK: Lookups (binary searches)

        public func color(id: UInt32) -> Color? { colors.binarySearch(id, key: \.id) }
        public func category(id: UInt32) -> Category? { categories.binarySearch(id, key: \.id) }
        public func itemType(id: Character) -> ItemType? {
            guard let code = id.asciiValue else { return nil }
            return itemTypes.first { $0.code == code }
        }
        public func relationship(id: UInt32) -> Relationship? { relationships.binarySearch(id, key: \.id) }
        public func relationshipMatch(id: UInt32) -> RelationshipMatch? { relationshipMatches.binarySearch(id, key: \.id) }

        /// Searches BrickLink colors, then LDraw-only extras.
        public func color(ldrawID: Int32) -> Color? {
            colors.first { $0.ldrawID == ldrawID } ?? ldrawExtraColors.first { $0.ldrawID == ldrawID }
        }

        /// Which parts LDraw's part files are. Decodes the whole section, so keep the result. `nil` if the file has none (or a
        /// newer layout); a corrupt one throws here, never when opening the catalog.
        public func ldrawPartMap() throws -> LDrawPartMap? {
            guard var section = ldrawPartSection else { return nil }
            return try LDrawPartMap(from: &section)
        }

        /// The item in the file, else in the on-device supplement. Items are sorted by (item type code, id bytes).
        public func item(typeID: Character, id: String) -> Item? {
            ownItem(typeID: typeID, id: id) ?? supplement?.ownItem(typeID: typeID, id: id)
        }

        /// The item in this file only, ignoring the supplement.
        public func ownItem(typeID: Character, id: String) -> Item? {
            guard let type = itemType(id: typeID) else { return nil }
            let needle = Array(id.utf8)
            var lo = 0, hi = itemRecords.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if compareItem(at: mid, typeCode: type.code, id: needle) < 0 { lo = mid + 1 } else { hi = mid }
            }
            guard lo < itemRecords.count, compareItem(at: lo, typeCode: type.code, id: needle) == 0 else { return nil }
            return Item(catalog: self, index: lo)
        }

        /// Changelog entries for an old type+id (e.g. `P3001old`), to follow BrickLink renumberings.
        public func itemChanges(fromItemTypeAndID typeAndID: String) -> [ItemChangeLogEntry] {
            itemChangelog.filter { $0.fromItemTypeAndID == typeAndID }
        }

        func typeCode(ofItemAt index: Int) -> UInt8 {
            let type = itemRecords[index].itemTypeIndex
            return type == ItemRecord.none8 ? 0 : itemTypes[Int(type)].code
        }

        func compareItem(at index: Int, typeCode: UInt8, id: [UInt8]) -> Int {
            let code = self.typeCode(ofItemAt: index)
            if code != typeCode { return Int(code) - Int(typeCode) }
            let o = Int(itemRecords[index].idOffset), len = Int(file.load(o, as: UInt32.self))
            let c = id.withUnsafeBytes { memcmp(file.base + o + 4, $0.baseAddress ?? file.base, min(len, id.count)) }
            return c != 0 ? Int(c) : len - id.count
        }

        /// Rejects a corrupt file now instead of trapping later.
        func validate() throws {
            let colorCount = colors.count, categoryCount = categories.count, typeCount = itemTypes.count
            let itemCount = itemRecords.count, fileCount = file.count
            func check(_ i: Int, _ count: Int, _ what: StaticString) throws {
                guard i < count else { throw CatalogError.corrupt("\(what) index \(i) is out of range (\(count))") }
            }
            for t in itemTypes { for c in t.categoryIndexes { try check(Int(c), categoryCount, "item-type category") } }
            for m in relationshipMatches { for i in m.itemIndexes { try check(Int(i), itemCount, "relationship-match item") } }
            for index in 0 ..< itemCount {
                let rec = itemRecords[index]
                for o in [rec.idOffset, rec.nameOffset] {
                    guard Int(o) + 4 <= fileCount, Int(o) + 4 + Int(file.load(Int(o), as: UInt32.self)) <= fileCount else {
                        throw CatalogError.corrupt("string of item \(index) out of bounds")
                    }
                }
                var o = Int(rec.arraysOffset)
                for size in Item.Field.elementSizes {
                    guard o + 4 <= fileCount else { throw CatalogError.corrupt("arrays of item \(index) out of bounds") }
                    o += 4 + Int(file.load(o, as: UInt32.self)) * size
                    guard o <= fileCount else { throw CatalogError.corrupt("arrays of item \(index) out of bounds") }
                }
                if rec.itemTypeIndex != ItemRecord.none8 { try check(Int(rec.itemTypeIndex), typeCount, "item-type") }
                if rec.defaultColorIndex != ItemRecord.none16 { try check(Int(rec.defaultColorIndex), colorCount, "default-color") }
                let item = Item(catalog: self, index: index)
                for c in item.categoryIndexes { try check(Int(c), categoryCount, "category") }
                for c in item.knownColorIndexes { try check(Int(c), colorCount, "known-color") }
                for co in item.consistsOf {
                    try check(co.itemIndex, itemCount, "consists-of item")
                    try check(co.colorIndex, colorCount, "consists-of color")
                }
                for p in item.pccs { try check(p.colorIndex, colorCount, "PCC color") }
                for e in item.appearsInEntries {
                    try check(e.colorIndex, colorCount, "appears-in color")
                    try check(e.itemIndex, itemCount, "appears-in item")
                }
            }
        }
    }
}

// MARK: - Items

extension BrickLink {
    /// Fixed-size item record (24 bytes): id/name string offsets, item arrays offset, weight, default color,
    /// item type, years. Read in place from the map.
    struct ItemRecord: PackedElement {
        static let none8: UInt8 = 0xff
        static let none16: UInt16 = 0xffff

        var idOffset: UInt32
        var nameOffset: UInt32
        var arraysOffset: UInt32
        var weight: Float
        var defaultColorIndex: UInt16 // 0xffff = none
        var itemTypeIndex: UInt8      // 0xff = none
        var yearFrom: UInt8           // years since 1900, 0 = unknown
        var yearTo: UInt8             // 0 = same as yearFrom

        static var _packedSize: Int { 24 }
        init(_packed p: UnsafeRawPointer) {
            func u32(_ o: Int) -> UInt32 { UInt32(littleEndian: p.loadUnaligned(fromByteOffset: o, as: UInt32.self)) }
            idOffset = u32(0)
            nameOffset = u32(4)
            arraysOffset = u32(8)
            weight = Float(bitPattern: u32(12))
            defaultColorIndex = UInt16(littleEndian: p.loadUnaligned(fromByteOffset: 16, as: UInt16.self))
            itemTypeIndex = p.load(fromByteOffset: 18, as: UInt8.self)
            yearFrom = p.load(fromByteOffset: 19, as: UInt8.self)
            yearTo = p.load(fromByteOffset: 20, as: UInt8.self)
        }
    }

    public struct Items: RandomAccessCollection, Sendable {
        public let catalog: Catalog
        public var startIndex: Int { 0 }
        public var endIndex: Int { catalog.itemRecords.count }
        public subscript(index: Int) -> Item { Item(catalog: catalog, index: index) }
    }

    /// A catalog item: a lightweight handle (catalog + index) that decodes fields on access.
    public struct Item: Hashable, Sendable {
        public let catalog: Catalog
        /// Position in `Catalog.items`.
        public let index: Int

        public init(catalog: Catalog, index: Int) {
            self.catalog = catalog
            self.index = index
        }

        var record: ItemRecord { catalog.itemRecords[index] }
        var file: MappedFile { catalog.file }

        public var id: String { file.utf8String(at: Int(record.idOffset)) }
        public var name: String { file.utf8String(at: Int(record.nameOffset)) }
        public var itemTypeIndex: Int? { record.itemTypeIndex == ItemRecord.none8 ? nil : Int(record.itemTypeIndex) }
        public var itemType: ItemType? { itemTypeIndex.map { catalog.itemTypes[$0] } }
        public var itemTypeID: Character? { itemType?.id }
        /// e.g. `P3001`, the key used by the changelog.
        public var itemTypeAndID: String { (itemTypeID.map(String.init) ?? "") + id }
        public var defaultColorIndex: Int? { record.defaultColorIndex == ItemRecord.none16 ? nil : Int(record.defaultColorIndex) }
        public var defaultColor: Color? { defaultColorIndex.map { catalog.colors[$0] } }
        /// Grams (0 in the published catalog, which has none; items fetched from BrickLink carry theirs).
        public var weight: Double { Double(record.weight) }
        public var yearReleased: Int? { record.yearFrom == 0 ? nil : Int(record.yearFrom) + 1900 }
        public var yearLastProduced: Int? { record.yearTo == 0 ? yearReleased : Int(record.yearTo) + 1900 }

        /// Main category first, then any additional ones.
        public var categoryIndexes: PackedArray<UInt16> { array(.categories) }
        public var category: Category? { categoryIndexes.first.map { catalog.categories[Int($0)] } }
        public var categories: [Category] { categoryIndexes.map { catalog.categories[Int($0)] } }

        public var knownColorIndexes: PackedArray<UInt16> { array(.knownColors) }
        /// Colors this item is known to exist in (the "not applicable" color 0 for colorless types).
        public var knownColors: [Color] {
            if itemType?.hasColors == true { return knownColorIndexes.map { catalog.colors[Int($0)] } }
            return catalog.color(id: 0).map { [$0] } ?? []
        }

        public var consistsOf: PackedArray<ConsistsOf> { array(.consistsOf) }
        public var hasInventory: Bool { !consistsOf.isEmpty }
        public var relationshipMatchIDs: PackedArray<UInt16> { array(.relationshipMatchIDs) }
        public var relationshipMatches: [RelationshipMatch] { relationshipMatchIDs.compactMap { catalog.relationshipMatch(id: UInt32($0)) } }
        public var dimensions: PackedArray<Dimensions> { array(.dimensions) }
        public var pccs: PackedArray<PCC> { array(.pccs) }
        /// The color a part color code maps to for this item (PCCs are sorted by code).
        public func color(forPCC code: UInt32) -> Color? {
            let p = pccs
            var lo = 0, hi = p.count
            while lo < hi { let mid = (lo + hi) / 2; if p[mid].code < code { lo = mid + 1 } else { hi = mid } }
            return lo < p.count && p[lo].code == code ? catalog.colors[p[lo].colorIndex] : nil
        }
        /// Alternate BrickLink ids, comma separated.
        public var alternateIDs: String { file.utf8String(at: arrayLocation(.alternateIDs).prefixOffset) }

        /// Sets/minifigs/... this item appears in, grouped by color (only `colorIndex` if given), in catalog order.
        public func appearsIn(colorIndex: Int? = nil) -> [AppearsIn] {
            var result: [AppearsIn] = []
            for entry in appearsInEntries where colorIndex == nil || entry.colorIndex == colorIndex {
                if result.last?.colorIndex == entry.colorIndex {
                    let last = result.removeLast()
                    result.append(AppearsIn(colorIndex: last.colorIndex, entries: last.entries + [(entry.quantity, entry.itemIndex)]))
                } else {
                    result.append(AppearsIn(colorIndex: entry.colorIndex, entries: [(entry.quantity, entry.itemIndex)]))
                }
            }
            return result
        }

        var appearsInEntries: PackedArray<AppearsInEntry> { array(.appearsIn) }

        public static func == (a: Item, b: Item) -> Bool { a.catalog === b.catalog && a.index == b.index }
        public func hash(into h: inout Hasher) { h.combine(ObjectIdentifier(catalog)); h.combine(index) }

        /// Item arrays, length-prefixed (u32 count), in this order from `arraysOffset`.
        enum Field: Int, CaseIterable {
            case appearsIn, consistsOf, knownColors, categories, relationshipMatchIDs, dimensions, pccs, alternateIDs
            static let elementSizes = [8, 12, 2, 2, 2, 16, 8, 1]
        }

        func arrayLocation(_ field: Field) -> (prefixOffset: Int, count: Int) {
            var o = Int(record.arraysOffset)
            for f in 0 ..< field.rawValue {
                o += 4 + Int(file.load(o, as: UInt32.self)) * Field.elementSizes[f]
            }
            return (o, Int(file.load(o, as: UInt32.self)))
        }

        func array<T>(_ field: Field) -> PackedArray<T> {
            let (o, n) = arrayLocation(field)
            return PackedArray(file: file, prefixOffset: o, count: n)
        }
    }

    /// One appears-in entry: color index (u16), quantity (u16), item index (u32); grouped by color.
    struct AppearsInEntry: PackedElement {
        let colorIndex: Int
        let quantity: Int
        let itemIndex: Int
        static var _packedSize: Int { 8 }
        init(_packed p: UnsafeRawPointer) {
            colorIndex = Int(UInt16(littleEndian: p.loadUnaligned(as: UInt16.self)))
            quantity = Int(UInt16(littleEndian: p.loadUnaligned(fromByteOffset: 2, as: UInt16.self)))
            itemIndex = Int(UInt32(littleEndian: p.loadUnaligned(fromByteOffset: 4, as: UInt32.self)))
        }
    }
}

// MARK: - Reading

/// Bounds-checked little-endian cursor over a catalog file.
struct CatalogReader {
    let file: MappedFile
    var position: Int
    var limit: Int

    @inline(__always) mutating func ensure(_ n: Int) throws {
        guard n >= 0, position &+ n <= limit else {
            throw BrickLink.CatalogError.corrupt("read of \(n) bytes past the end at position \(position)")
        }
    }

    @inline(__always) mutating func read<T: FixedWidthInteger>(_: T.Type = T.self) throws -> T {
        try ensure(MemoryLayout<T>.size)
        defer { position &+= MemoryLayout<T>.size }
        return file.load(position)
    }

    mutating func float() throws -> Float { Float(bitPattern: try read(UInt32.self)) }

    mutating func string() throws -> String {
        let offset = position
        let count = Int(try read(UInt32.self))
        try ensure(count)
        position += count
        return file.utf8String(at: offset)
    }

    /// RGBA, or nil when the alpha *and* a "valid" byte are zero: 5 bytes (valid, r, g, b, a).
    mutating func rgba() throws -> BrickLink.RGBA? {
        let valid: UInt8 = try read(), r: UInt8 = try read(), g: UInt8 = try read(), b: UInt8 = try read(), a: UInt8 = try read()
        return valid == 0 ? nil : BrickLink.RGBA(red: r, green: g, blue: b, alpha: a)
    }

    mutating func color(index: Int) throws -> BrickLink.Color {
        let id: UInt32 = try read(), name = try string(), ldrawID = Int32(bitPattern: try read(UInt32.self))
        let rgb = try rgba(), type = BrickLink.ColorType(rawValue: try read()), popularity = try float()
        let yearFrom: UInt16 = try read(), yearTo: UInt16 = try read()
        let ldrawColor = try rgba(), ldrawEdgeColor = try rgba(), luminance = try float()
        let pMin = try float(), pMax = try float(), pColor = try rgba(), pFraction = try float(), pVFraction = try float()
        return BrickLink.Color(index: index, id: id, name: name, rgb: rgb, type: type, ldrawID: ldrawID, ldrawColor: ldrawColor,
                               ldrawEdgeColor: ldrawEdgeColor, luminance: luminance, particleMinSize: pMin, particleMaxSize: pMax,
                               particleFraction: pFraction, particleVFraction: pVFraction, particleColor: pColor,
                               popularity: popularity, yearReleased: Int(yearFrom), yearLastProduced: Int(yearTo))
    }

    /// A length-prefixed array elsewhere in the file (absolute `offset` of its count).
    func array<T>(at offset: Int, elementSize: Int) throws -> BrickLink.PackedArray<T> {
        guard offset + 4 <= file.count else { throw BrickLink.CatalogError.corrupt("array at \(offset) out of bounds") }
        let n = Int(file.load(offset, as: UInt32.self))
        guard offset + 4 + n * elementSize <= file.count else { throw BrickLink.CatalogError.corrupt("array at \(offset) out of bounds") }
        return BrickLink.PackedArray(file: file, prefixOffset: offset, count: n)
    }
}

extension RandomAccessCollection where Index == Int {
    /// Binary search over a collection sorted by `key`.
    func binarySearch<K: Comparable>(_ needle: K, key: (Element) -> K) -> Element? {
        var lo = startIndex, hi = endIndex
        while lo < hi {
            let mid = (lo + hi) / 2
            if key(self[mid]) < needle { lo = mid + 1 } else { hi = mid }
        }
        return lo < endIndex && key(self[lo]) == needle ? self[lo] : nil
    }
}
