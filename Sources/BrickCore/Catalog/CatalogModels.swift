import Foundation

/// BrickLink catalog types, namespaced to avoid clashing with SwiftUI's `Color` and friends.
/// References between them are indices into the owning `BrickLink.Catalog`'s arrays.
public enum BrickLink {}

extension BrickLink {
    /// An 8-bit-per-channel color.
    public struct RGBA: Hashable, Sendable {
        public var red, green, blue, alpha: UInt8

        public init(red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8 = 255) {
            self.red = red
            self.green = green
            self.blue = blue
            self.alpha = alpha
        }
    }

    /// A color's finish. Several can apply (e.g. transparent + glitter).
    public struct ColorType: OptionSet, Hashable, Sendable {
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }

        public static let solid = Self(rawValue: 1 << 0)
        public static let transparent = Self(rawValue: 1 << 1)
        public static let chrome = Self(rawValue: 1 << 2)
        public static let metallic = Self(rawValue: 1 << 3)
        public static let pearl = Self(rawValue: 1 << 4)
        public static let satin = Self(rawValue: 1 << 5)
        public static let milky = Self(rawValue: 1 << 6)
        public static let glitter = Self(rawValue: 1 << 7)
        public static let speckle = Self(rawValue: 1 << 8)
        public static let modulex = Self(rawValue: 1 << 9)
    }

    public struct Color: Identifiable, Hashable, Sendable {
        public static let invalidID = UInt32.max

        /// Position in `Catalog.colors` (or `ldrawExtraColors`).
        public let index: Int
        /// BrickLink color id.
        public let id: UInt32
        public let name: String
        public let rgb: RGBA?
        public let type: ColorType
        public let ldrawID: Int32
        public let ldrawColor: RGBA?
        public let ldrawEdgeColor: RGBA?
        public let luminance: Float
        public let particleMinSize: Float
        public let particleMaxSize: Float
        public let particleFraction: Float
        public let particleVFraction: Float
        public let particleColor: RGBA?
        let rawPopularity: Float
        let rawYearFrom: UInt16
        let rawYearTo: UInt16

        public var popularity: Float { max(rawPopularity, 0) }
        public var yearReleased: Int? { rawYearFrom == 0 ? nil : Int(rawYearFrom) }
        public var yearLastProduced: Int? { rawYearTo == 0 ? nil : Int(rawYearTo) }
        public var hasParticles: Bool { particleMinSize != 0 && particleMaxSize != 0 }

        /// - Parameter popularity: Negative = unknown (reads as 0).
        public init(index: Int = 0, id: UInt32, name: String, rgb: RGBA?, type: ColorType, ldrawID: Int32 = -1,
                    ldrawColor: RGBA? = nil, ldrawEdgeColor: RGBA? = nil, luminance: Float = 0,
                    particleMinSize: Float = 0, particleMaxSize: Float = 0, particleFraction: Float = 0,
                    particleVFraction: Float = 0, particleColor: RGBA? = nil,
                    popularity: Float = -1, yearReleased: Int? = nil, yearLastProduced: Int? = nil) {
            self.index = index
            self.id = id
            self.name = name
            self.rgb = rgb
            self.type = type
            self.ldrawID = ldrawID
            self.ldrawColor = ldrawColor
            self.ldrawEdgeColor = ldrawEdgeColor
            self.luminance = luminance
            self.particleMinSize = particleMinSize
            self.particleMaxSize = particleMaxSize
            self.particleFraction = particleFraction
            self.particleVFraction = particleVFraction
            self.particleColor = particleColor
            self.rawPopularity = popularity
            self.rawYearFrom = UInt16(clamping: yearReleased ?? 0)
            self.rawYearTo = UInt16(clamping: yearLastProduced ?? 0)
        }

        func with(index: Int) -> Color {
            Color(index: index, id: id, name: name, rgb: rgb, type: type, ldrawID: ldrawID, ldrawColor: ldrawColor,
                  ldrawEdgeColor: ldrawEdgeColor, luminance: luminance, particleMinSize: particleMinSize,
                  particleMaxSize: particleMaxSize, particleFraction: particleFraction, particleVFraction: particleVFraction,
                  particleColor: particleColor, popularity: rawPopularity, yearReleased: yearReleased, yearLastProduced: yearLastProduced)
        }
    }

    public struct Category: Identifiable, Hashable, Sendable {
        public static let invalidID = UInt32.max

        public let index: Int
        public let id: UInt32
        public let name: String
        let rawYearFrom, rawYearTo, rawYearRecency: UInt8
        /// Bit n set: category has inventories for the item type at index n.
        let inventoryMask: UInt8

        public var yearReleased: Int? { rawYearFrom == 0 ? nil : Int(rawYearFrom) + 1900 }
        public var yearLastProduced: Int? { rawYearTo == 0 ? nil : Int(rawYearTo) + 1900 }
        public var yearRecency: Int? { rawYearRecency == 0 ? nil : Int(rawYearRecency) + 1900 }
        public var hasInventories: Bool { inventoryMask != 0 }
        public func hasInventories(itemTypeIndex: Int) -> Bool {
            (0 ..< 8).contains(itemTypeIndex) && inventoryMask & (1 << itemTypeIndex) != 0
        }

        /// - Parameter inventoryItemTypeIndexes: Item types (by index) that have inventories in this category.
        public init(index: Int = 0, id: UInt32, name: String, yearReleased: Int? = nil, yearLastProduced: Int? = nil,
                    yearRecency: Int? = nil, inventoryItemTypeIndexes: some Sequence<Int> = []) {
            func year(_ y: Int?) -> UInt8 { y.map { UInt8(clamping: $0 - 1900) } ?? 0 }
            self.init(index: index, id: id, name: name, rawYearFrom: year(yearReleased), rawYearTo: year(yearLastProduced),
                      rawYearRecency: year(yearRecency),
                      inventoryMask: inventoryItemTypeIndexes.reduce(0) { $1 < 8 ? $0 | 1 << $1 : $0 })
        }

        init(index: Int, id: UInt32, name: String, rawYearFrom: UInt8, rawYearTo: UInt8, rawYearRecency: UInt8, inventoryMask: UInt8) {
            self.index = index
            self.id = id
            self.name = name
            self.rawYearFrom = rawYearFrom
            self.rawYearTo = rawYearTo
            self.rawYearRecency = rawYearRecency
            self.inventoryMask = inventoryMask
        }

        func with(index: Int) -> Category {
            Category(index: index, id: id, name: name, rawYearFrom: rawYearFrom, rawYearTo: rawYearTo,
                     rawYearRecency: rawYearRecency, inventoryMask: inventoryMask)
        }
    }

    public struct ItemType: Identifiable, Hashable, Sendable {
        public let index: Int
        /// The single-character BrickLink type code as an ASCII byte (`P`, `S`, `M`, ...).
        public let code: UInt8
        public let name: String
        public let hasInventories: Bool
        public let hasColors: Bool
        public let hasWeight: Bool
        public let hasSubConditions: Bool
        public let categoryIndexes: [UInt16]

        public var id: Character { Character(Unicode.Scalar(code)) }

        public init(index: Int = 0, code: UInt8, name: String, hasInventories: Bool, hasColors: Bool, hasWeight: Bool,
                    hasSubConditions: Bool, categoryIndexes: [UInt16]) {
            self.index = index
            self.code = code
            self.name = name
            self.hasInventories = hasInventories
            self.hasColors = hasColors
            self.hasWeight = hasWeight
            self.hasSubConditions = hasSubConditions
            self.categoryIndexes = categoryIndexes
        }

        func with(index: Int) -> ItemType {
            ItemType(index: index, code: code, name: name, hasInventories: hasInventories, hasColors: hasColors,
                     hasWeight: hasWeight, hasSubConditions: hasSubConditions, categoryIndexes: categoryIndexes)
        }
    }

    public struct ItemChangeLogEntry: Identifiable, Hashable, Sendable {
        public let id: UInt32
        public let julianDay: UInt32
        /// Item type code followed by the item id, e.g. `P3001`.
        public let fromItemTypeAndID: String
        public let toItemTypeAndID: String

        public var date: Date { julianDayToDate(julianDay) }
        public var fromItemTypeID: Character? { fromItemTypeAndID.first }
        public var fromItemID: Substring { fromItemTypeAndID.dropFirst() }
        public var toItemTypeID: Character? { toItemTypeAndID.first }
        public var toItemID: Substring { toItemTypeAndID.dropFirst() }

        public init(id: UInt32, julianDay: UInt32, fromItemTypeAndID: String, toItemTypeAndID: String) {
            self.id = id
            self.julianDay = julianDay
            self.fromItemTypeAndID = fromItemTypeAndID
            self.toItemTypeAndID = toItemTypeAndID
        }
    }

    public struct ColorChangeLogEntry: Identifiable, Hashable, Sendable {
        public let id: UInt32
        public let julianDay: UInt32
        public let fromColorID: UInt32
        public let toColorID: UInt32

        public var date: Date { julianDayToDate(julianDay) }

        public init(id: UInt32, julianDay: UInt32, fromColorID: UInt32, toColorID: UInt32) {
            self.id = id
            self.julianDay = julianDay
            self.fromColorID = fromColorID
            self.toColorID = toColorID
        }
    }

    public struct Relationship: Identifiable, Hashable, Sendable {
        public let id: UInt32
        public let name: String
        public let count: UInt32

        public init(id: UInt32, name: String, count: UInt32) {
            self.id = id
            self.name = name
            self.count = count
        }
    }

    public struct RelationshipMatch: Identifiable, Sendable {
        public let id: UInt32
        public let relationshipID: UInt32
        public let itemIndexes: PackedArray<UInt32>
    }

    /// Known inconsistencies in the XML BrickLink hands out, recorded by whoever publishes the catalog so
    /// readers and writers can compensate. Without that information, assume `all`.
    public struct XMLWorkarounds: OptionSet, Hashable, Sendable {
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }

        /// Lot remarks arrive (and must be sent) HTML-escaped twice.
        public static let doubleEscapedRemarks = Self(rawValue: 1 << 0)
        /// Lot comments (descriptions) arrive (and must be sent) HTML-escaped twice.
        public static let doubleEscapedComments = Self(rawValue: 1 << 1)
        /// Order downloads leave `&` and friends unescaped inside text fields.
        public static let unescapedOrderText = Self(rawValue: 1 << 2)
        /// Order quantities use thousands separators (`1,752`).
        public static let groupedOrderQuantities = Self(rawValue: 1 << 3)

        public static let all: Self = [.doubleEscapedRemarks, .doubleEscapedComments, .unescapedOrderText, .groupedOrderQuantities]
    }
}

// MARK: - Per-item records stored inline in the catalog file

extension BrickLink {
    /// One entry of an item's inventory. Stored as 12 bytes: item index (u32), color index (u16),
    /// quantity (u16), flags (u8: extra, alternate, counterpart), alternate id (u8), 2 bytes padding.
    public struct ConsistsOf: Hashable, Sendable, PackedElement {
        public let quantity: Int
        public let itemIndex: Int
        public let colorIndex: Int
        public let isExtra: Bool
        public let isAlternate: Bool
        public let alternateID: Int
        public let isCounterPart: Bool

        public init(quantity: Int, itemIndex: Int, colorIndex: Int, isExtra: Bool = false, isAlternate: Bool = false,
                    alternateID: Int = 0, isCounterPart: Bool = false) {
            self.quantity = quantity
            self.itemIndex = itemIndex
            self.colorIndex = colorIndex
            self.isExtra = isExtra
            self.isAlternate = isAlternate
            self.alternateID = alternateID
            self.isCounterPart = isCounterPart
        }

        public static var _packedSize: Int { 12 }
        public init(_packed p: UnsafeRawPointer) {
            itemIndex = Int(UInt32(littleEndian: p.loadUnaligned(as: UInt32.self)))
            colorIndex = Int(UInt16(littleEndian: p.loadUnaligned(fromByteOffset: 4, as: UInt16.self)))
            quantity = Int(UInt16(littleEndian: p.loadUnaligned(fromByteOffset: 6, as: UInt16.self)))
            let flags = p.load(fromByteOffset: 8, as: UInt8.self)
            isExtra = flags & 1 != 0
            isAlternate = flags & 2 != 0
            isCounterPart = flags & 4 != 0
            alternateID = Int(p.load(fromByteOffset: 9, as: UInt8.self))
        }

        func write(to w: inout CatalogWriter.Buffer) {
            w.append(UInt32(itemIndex))
            w.append(UInt16(clamping: colorIndex))
            w.append(UInt16(clamping: quantity))
            w.append(UInt8((isExtra ? 1 : 0) | (isAlternate ? 2 : 0) | (isCounterPart ? 4 : 0)))
            w.append(UInt8(clamping: alternateID))
            w.append(UInt16(0))
        }
    }

    /// Part color code → color. Stored as code (u32) + color index (u32).
    public struct PCC: Hashable, Sendable, PackedElement {
        public let code: UInt32
        public let colorIndex: Int

        public init(code: UInt32, colorIndex: Int) {
            self.code = code
            self.colorIndex = colorIndex
        }

        public static var _packedSize: Int { 8 }
        public init(_packed p: UnsafeRawPointer) {
            code = UInt32(littleEndian: p.loadUnaligned(as: UInt32.self))
            colorIndex = Int(UInt32(littleEndian: p.loadUnaligned(fromByteOffset: 4, as: UInt32.self)))
        }
    }

    /// Dimensions parsed from an item name. Stored as three floats + offset (u8) + length (u8) + 2 bytes padding.
    public struct Dimensions: Hashable, Sendable, PackedElement {
        public let x, y, z: Float
        /// UTF-16 offset and length of the dimensions text inside the item name.
        public let offset, length: Int

        public init(x: Float, y: Float, z: Float, offset: Int, length: Int) {
            self.x = x
            self.y = y
            self.z = z
            self.offset = offset
            self.length = length
        }

        public static var _packedSize: Int { 16 }
        public init(_packed p: UnsafeRawPointer) {
            func float(_ o: Int) -> Float { Float(bitPattern: UInt32(littleEndian: p.loadUnaligned(fromByteOffset: o, as: UInt32.self))) }
            x = float(0); y = float(4); z = float(8)
            offset = Int(p.load(fromByteOffset: 12, as: UInt8.self)); length = Int(p.load(fromByteOffset: 13, as: UInt8.self))
        }
        public var isValid: Bool { x != 0 && y != 0 }
    }

    /// Items an item appears in, for one color.
    public struct AppearsIn: Sendable {
        public let colorIndex: Int
        public let entries: [(quantity: Int, itemIndex: Int)]

        public init(colorIndex: Int, entries: [(quantity: Int, itemIndex: Int)]) {
            self.colorIndex = colorIndex
            self.entries = entries
        }
    }
}

extension UInt16: PackedElement {
    public static var _packedSize: Int { 2 }
    public init(_packed p: UnsafeRawPointer) { self = UInt16(littleEndian: p.loadUnaligned(as: UInt16.self)) }
}

extension UInt32: PackedElement {
    public static var _packedSize: Int { 4 }
    public init(_packed p: UnsafeRawPointer) { self = UInt32(littleEndian: p.loadUnaligned(as: UInt32.self)) }
}

/// An element type stored inline in the catalog file. Implementation detail of `PackedArray`.
public protocol PackedElement: Sendable {
    static var _packedSize: Int { get }
    init(_packed: UnsafeRawPointer)
}

extension BrickLink {
    /// A zero-copy view of a length-prefixed array inside the memory-mapped catalog file.
    public struct PackedArray<Element: PackedElement>: RandomAccessCollection, Sendable {
        let file: MappedFile
        let offset: UInt32 // first element
        public let count: Int

        init(file: MappedFile, prefixOffset: Int, count: Int) {
            self.file = file
            self.offset = UInt32(prefixOffset + 4)
            self.count = count
        }

        public var startIndex: Int { 0 }
        public var endIndex: Int { count }
        public subscript(i: Int) -> Element {
            precondition(i >= 0 && i < count, "PackedArray index out of range")
            return Element(_packed: file.base + Int(offset) + i * Element._packedSize)
        }
    }
}

/// Julian day number → midnight UTC of that day.
public func julianDayToDate(_ jd: UInt32) -> Date {
    Date(timeIntervalSince1970: (Double(jd) - 2_440_588) * 86_400) // 1970-01-01 is JD 2440588
}
