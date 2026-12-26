import Foundation

extension BrickLink {
    /// One item for `CatalogWriter`. Indexes refer to the writer's colors, categories, item types and items.
    public struct CatalogItem: Sendable {
        public var id: String
        public var name: String
        public var itemTypeIndex: Int?
        public var defaultColorIndex: Int?
        public var weight: Double
        public var yearReleased: Int?
        /// `nil` = same as `yearReleased`.
        public var yearLastProduced: Int?
        /// Main category first.
        public var categoryIndexes: [Int]
        public var knownColorIndexes: [Int]
        public var consistsOf: [ConsistsOf]
        public var appearsIn: [AppearsIn]
        public var relationshipMatchIDs: [Int]
        public var dimensions: [Dimensions]
        /// Sorted by code.
        public var pccs: [PCC]
        public var alternateIDs: String

        public init(id: String, name: String, itemTypeIndex: Int?, defaultColorIndex: Int? = nil, weight: Double = 0,
                    yearReleased: Int? = nil, yearLastProduced: Int? = nil, categoryIndexes: [Int] = [],
                    knownColorIndexes: [Int] = [], consistsOf: [ConsistsOf] = [], appearsIn: [AppearsIn] = [],
                    relationshipMatchIDs: [Int] = [], dimensions: [Dimensions] = [], pccs: [PCC] = [], alternateIDs: String = "") {
            self.id = id
            self.name = name
            self.itemTypeIndex = itemTypeIndex
            self.defaultColorIndex = defaultColorIndex
            self.weight = weight
            self.yearReleased = yearReleased
            self.yearLastProduced = yearLastProduced
            self.categoryIndexes = categoryIndexes
            self.knownColorIndexes = knownColorIndexes
            self.consistsOf = consistsOf
            self.appearsIn = appearsIn
            self.relationshipMatchIDs = relationshipMatchIDs
            self.dimensions = dimensions
            self.pccs = pccs
            self.alternateIDs = alternateIDs
        }
    }

    public struct CatalogRelationshipMatch: Sendable {
        public var id: UInt32
        public var relationshipID: UInt32
        public var itemIndexes: [Int]

        public init(id: UInt32, relationshipID: UInt32, itemIndexes: [Int]) {
            self.id = id
            self.relationshipID = relationshipID
            self.itemIndexes = itemIndexes
        }
    }
}

/// Writes BKCT catalog files (read by `BrickLink.Catalog`). Fill in the catalog, `append` items in order
/// (sorted by item type code, then id bytes), then `write(to:)`.
///
/// Layout (little endian): `BKCT`, version (u32), section count (u32), reserved (u32), then one
/// (tag, offset, size) u32 triple per section. Strings are a u32 byte count + UTF-8. Item records are fixed
/// size and point into the `DATA` section (strings and per-item arrays); see `Catalog.md`.
public struct CatalogWriter {
    static let magic = tag("BKCT")

    enum Section: CaseIterable {
        case meta, colors, ldrawColors, categories, itemTypes, itemChangelog, colorChangelog, relationships, data
        case relationshipMatches, items, ldrawParts

        var tagValue: UInt32 {
            switch self {
            case .meta: tag("META")
            case .colors: tag("COLR")
            case .ldrawColors: tag("LCOL")
            case .categories: tag("CATG")
            case .itemTypes: tag("TYPE")
            case .itemChangelog: tag("ICHG")
            case .colorChangelog: tag("CCHG")
            case .relationships: tag("RELS")
            case .data: tag("DATA")
            case .relationshipMatches: tag("RELM")
            case .items: tag("ITEM")
            case .ldrawParts: tag("LDPT")
            }
        }
    }

    public var generationDate: Date
    public var latestChangelogID: UInt32 = 0
    public var xmlWorkarounds: BrickLink.XMLWorkarounds = .all
    /// Sorted by id.
    public var colors: [BrickLink.Color] = []
    public var ldrawExtraColors: [BrickLink.Color] = []
    /// Sorted by id.
    public var categories: [BrickLink.Category] = []
    public var itemTypes: [BrickLink.ItemType] = []
    public var itemChangelog: [BrickLink.ItemChangeLogEntry] = []
    public var colorChangelog: [BrickLink.ColorChangeLogEntry] = []
    /// Sorted by id.
    public var relationships: [BrickLink.Relationship] = []
    /// Sorted by id.
    public var relationshipMatches: [BrickLink.CatalogRelationshipMatch] = []
    /// `nil` leaves the section out.
    public var ldrawPartMap: BrickLink.LDrawPartMap?

    private var records = Buffer()
    private var blob = Buffer()
    private var itemCount = 0
    private var lastKey: (UInt8, [UInt8])?

    public init(generationDate: Date = .now) {
        self.generationDate = generationDate
    }

    /// Adds the next item. Items must come sorted by (item type code, id bytes), so lookups can binary search.
    public mutating func append(_ item: BrickLink.CatalogItem) throws {
        let code = item.itemTypeIndex.map { itemTypes[$0].code } ?? 0
        let key = (code, Array(item.id.utf8))
        if let lastKey, !(lastKey.0 < key.0 || (lastKey.0 == key.0 && lastKey.1.lexicographicallyPrecedes(key.1))) {
            throw BrickLink.CatalogError.unsorted("\(item.id) after \(String(decoding: lastKey.1, as: UTF8.self))")
        }
        lastKey = key

        // Offsets in DATA are relative here and made absolute in `write(to:)`.
        let idOffset = blob.count
        blob.append(item.id)
        let nameOffset = blob.count
        blob.append(item.name)
        let arraysOffset = blob.count

        let appears = item.appearsIn.flatMap { group in
            group.entries.map { (group.colorIndex, $0.quantity, $0.itemIndex) }
        }
        blob.append(UInt32(appears.count))
        for (color, quantity, index) in appears {
            blob.append(UInt16(clamping: color))
            blob.append(UInt16(clamping: quantity))
            blob.append(UInt32(index))
        }
        blob.append(UInt32(item.consistsOf.count))
        for c in item.consistsOf { c.write(to: &blob) }
        for list in [item.knownColorIndexes, item.categoryIndexes, item.relationshipMatchIDs] {
            blob.append(UInt32(list.count))
            for i in list { blob.append(UInt16(clamping: i)) }
        }
        blob.append(UInt32(item.dimensions.count))
        for d in item.dimensions {
            blob.append(d.x.bitPattern); blob.append(d.y.bitPattern); blob.append(d.z.bitPattern)
            blob.append(UInt8(clamping: d.offset)); blob.append(UInt8(clamping: d.length)); blob.append(UInt16(0))
        }
        blob.append(UInt32(item.pccs.count))
        for p in item.pccs.sorted(by: { $0.code < $1.code }) { blob.append(p.code); blob.append(UInt32(p.colorIndex)) }
        blob.append(item.alternateIDs)

        func year(_ y: Int?) -> UInt8 { y.map { UInt8(clamping: $0 - 1900) } ?? 0 }
        records.append(UInt32(idOffset))
        records.append(UInt32(nameOffset))
        records.append(UInt32(arraysOffset))
        records.append(Float(item.weight).bitPattern)
        records.append(item.defaultColorIndex.map { UInt16(clamping: $0) } ?? BrickLink.ItemRecord.none16)
        records.append(item.itemTypeIndex.map { UInt8(clamping: $0) } ?? BrickLink.ItemRecord.none8)
        records.append(year(item.yearReleased))
        records.append(item.yearLastProduced.map { year($0) } ?? 0)
        records.append(UInt8(0)); records.append(UInt16(0)) // padding to 24 bytes
        itemCount += 1
    }

    /// The whole file.
    public func data() throws -> Data {
        let sections = Section.allCases.filter { $0 != .ldrawParts || ldrawPartMap != nil }
        let headerSize = 16 + sections.count * 12
        var out = Buffer()
        out.append(Self.magic)
        out.append(BrickLink.Catalog.version)
        out.append(UInt32(sections.count))
        out.append(UInt32(0))
        let tableStart = out.count
        out.bytes.append(contentsOf: repeatElement(0, count: sections.count * 12))
        precondition(out.count == headerSize)

        var dataStart = 0
        for (i, section) in sections.enumerated() {
            let start = out.count
            switch section {
            case .meta:
                out.append(generationDate.timeIntervalSince1970.bitPattern)
                out.append(latestChangelogID)
                out.append(xmlWorkarounds.rawValue)
            case .colors: Self.write(colors, to: &out)
            case .ldrawColors: Self.write(ldrawExtraColors, to: &out)
            case .categories:
                out.append(UInt32(categories.count))
                for c in categories {
                    out.append(c.id); out.append(c.name)
                    out.append(c.rawYearFrom); out.append(c.rawYearTo); out.append(c.rawYearRecency); out.append(c.inventoryMask)
                }
            case .itemTypes:
                out.append(UInt32(itemTypes.count))
                for t in itemTypes {
                    out.append(t.code); out.append(t.name)
                    out.append(UInt8((t.hasInventories ? 1 : 0) | (t.hasColors ? 2 : 0) | (t.hasWeight ? 4 : 0) | (t.hasSubConditions ? 8 : 0)))
                    out.append(UInt32(t.categoryIndexes.count))
                    for c in t.categoryIndexes { out.append(c) }
                }
            case .itemChangelog:
                out.append(UInt32(itemChangelog.count))
                for e in itemChangelog { out.append(e.id); out.append(e.julianDay); out.append(e.fromItemTypeAndID); out.append(e.toItemTypeAndID) }
            case .colorChangelog:
                out.append(UInt32(colorChangelog.count))
                for e in colorChangelog { out.append(e.id); out.append(e.julianDay); out.append(e.fromColorID); out.append(e.toColorID) }
            case .relationships:
                out.append(UInt32(relationships.count))
                for r in relationships { out.append(r.id); out.append(r.name); out.append(r.count) }
            case .data:
                dataStart = out.count
                out.bytes.append(contentsOf: blob.bytes)
                // Relationship match item lists go here too, after the item data.
                for m in relationshipMatches {
                    out.append(UInt32(m.itemIndexes.count))
                    for i in m.itemIndexes { out.append(UInt32(i)) }
                }
            case .relationshipMatches:
                out.append(UInt32(relationshipMatches.count))
                var listOffset = dataStart + blob.count
                for m in relationshipMatches {
                    out.append(m.id); out.append(m.relationshipID); out.append(UInt32(listOffset))
                    listOffset += 4 + 4 * m.itemIndexes.count
                }
            case .items:
                out.append(UInt32(itemCount))
                // Rebase the three DATA offsets of each record.
                var rebased = records.bytes
                for r in 0 ..< itemCount {
                    for field in 0 ..< 3 {
                        let o = r * 24 + field * 4
                        let value = rebased[o ..< o + 4].withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self)) }
                        withUnsafeBytes(of: (value + UInt32(dataStart)).littleEndian) { rebased.replaceSubrange(o ..< o + 4, with: $0) }
                    }
                }
                out.bytes.append(contentsOf: rebased)
            case .ldrawParts: ldrawPartMap?.write(to: &out)
            }
            out.patch(UInt32(section.tagValue), at: tableStart + i * 12)
            out.patch(UInt32(start), at: tableStart + i * 12 + 4)
            out.patch(UInt32(out.count - start), at: tableStart + i * 12 + 8)
        }
        guard out.count < Int(UInt32.max) else { throw BrickLink.CatalogError.corrupt("catalog larger than 4 GB") }
        return Data(out.bytes)
    }

    /// Writes the file atomically.
    public func write(to url: URL) throws {
        try data().write(to: url, options: .atomic)
    }

    private static func write(_ colors: [BrickLink.Color], to out: inout Buffer) {
        out.append(UInt32(colors.count))
        for c in colors {
            out.append(c.id); out.append(c.name); out.append(UInt32(bitPattern: c.ldrawID))
            out.append(c.rgb); out.append(c.type.rawValue); out.append(c.rawPopularity.bitPattern)
            out.append(c.rawYearFrom); out.append(c.rawYearTo)
            out.append(c.ldrawColor); out.append(c.ldrawEdgeColor); out.append(c.luminance.bitPattern)
            out.append(c.particleMinSize.bitPattern); out.append(c.particleMaxSize.bitPattern); out.append(c.particleColor)
            out.append(c.particleFraction.bitPattern); out.append(c.particleVFraction.bitPattern)
        }
    }

    static func tag(_ s: StaticString) -> UInt32 {
        s.withUTF8Buffer { b in b.reversed().reduce(0) { $0 << 8 | UInt32($1) } }
    }

    static func tagName(_ tag: UInt32) -> String {
        String(decoding: withUnsafeBytes(of: tag.littleEndian) { Array($0) }, as: UTF8.self)
    }

    struct Buffer {
        var bytes: [UInt8] = []
        var count: Int { bytes.count }

        mutating func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { bytes.append(contentsOf: $0) }
        }

        mutating func append(_ string: String) {
            let utf8 = Array(string.utf8)
            append(UInt32(utf8.count))
            bytes.append(contentsOf: utf8)
        }

        mutating func append(_ rgba: BrickLink.RGBA?) {
            if let rgba {
                bytes.append(contentsOf: [1, rgba.red, rgba.green, rgba.blue, rgba.alpha])
            } else {
                bytes.append(contentsOf: [0, 0, 0, 0, 0])
            }
        }

        mutating func patch(_ value: UInt32, at offset: Int) {
            withUnsafeBytes(of: value.littleEndian) { bytes.replaceSubrange(offset ..< offset + 4, with: $0) }
        }
    }
}
