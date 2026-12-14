import Foundation
import Synchronization

extension BrickLink {
    /// An item by BrickLink type and id.
    public struct ItemKey: Hashable, Sendable {
        public var typeID: Character
        public var id: String

        public init(typeID: Character, id: String) {
            self.typeID = typeID
            self.id = id
        }

        /// e.g. `P3001`, as the changelog writes it.
        public var typeAndID: String { String(typeID) + id }
    }

    /// What this device learned about one item from BrickLink. The published catalog may not hold BrickLink's data,
    /// so entries live only in the user's own cache (`CatalogSupplement`).
    public struct SupplementEntry: Codable, Hashable, Sendable {
        /// One line of the item's inventory (a minifigure's parts, a set's contents).
        public struct Part: Codable, Hashable, Sendable {
            public var typeID: String
            public var id: String
            public var colorID: UInt32
            public var quantity: Int
            public var isExtra = false
            public var isAlternate = false
            public var isCounterPart = false
            /// BrickLink's match number: alternates share it.
            public var matchNo = 0

            public init(typeID: Character, id: String, colorID: UInt32, quantity: Int, isExtra: Bool = false,
                        isAlternate: Bool = false, isCounterPart: Bool = false, matchNo: Int = 0) {
                self.typeID = String(typeID)
                self.id = id
                self.colorID = colorID
                self.quantity = quantity
                self.isExtra = isExtra
                self.isAlternate = isAlternate
                self.isCounterPart = isCounterPart
                self.matchNo = matchNo
            }
        }

        public var typeID: String
        public var id: String
        public var name: String
        /// Grams; 0 = BrickLink has none.
        public var weight: Double
        public var categoryID: UInt32?
        public var yearReleased: Int?
        /// The inventory, once fetched (`nil` = not asked for, which is not the same as an empty inventory).
        public var parts: [Part]?
        public var fetched: Date

        public init(typeID: Character, id: String, name: String, weight: Double = 0, categoryID: UInt32? = nil,
                    yearReleased: Int? = nil, parts: [Part]? = nil, fetched: Date = .now) {
            self.typeID = String(typeID)
            self.id = id
            self.name = name
            self.weight = weight
            self.categoryID = categoryID
            self.yearReleased = yearReleased
            self.parts = parts
            self.fetched = fetched
        }

        public var key: ItemKey? { typeID.first.map { ItemKey(typeID: $0, id: id) } }
    }
}

/// Catalog data this device fetched from BrickLink on demand (`BrickLinkAPIClient.item`/`subsets`), cached on disk.
///
/// BrickLink's terms forbid redistributing its data, so this never goes into a published catalog: the entries live
/// in `entries.json` here, and the files are device-local. The source of truth is that JSON. A small BKCT is derived
/// from it for one base catalog (it shares the base's color, category and item type tables, and copies the base
/// items its inventories use, so every index in it is valid) and attached to the base with `Catalog.supplement`.
/// A new base catalog simply gets a freshly derived file. Lookups try the base first and the supplement only on a
/// miss, so a supplement costs nothing for items the base has.
public final class CatalogSupplement: Sendable {
    /// `Application Support/BrickKit/Supplement`
    public static var defaultDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "BrickKit/Supplement", directoryHint: .isDirectory)
    }

    /// How long a "BrickLink doesn't know this item" answer is trusted.
    static let missingLifetime: TimeInterval = 30 * 24 * 3600

    private struct Saved: Codable {
        var revision: UInt32 = 0
        var entries: [BrickLink.SupplementEntry] = []
        var missing: [String: Date] = [:]
    }

    private struct Budget: Codable {
        var day = ""
        var calls = 0
    }

    private struct State {
        var saved = Saved()
        var table: [String: BrickLink.SupplementEntry] = [:]
        var budget = Budget()
        weak var catalog: BrickLink.Catalog?
    }

    public let directory: URL
    private let state = Mutex(State())

    public init(directory: URL = CatalogSupplement.defaultDirectory) {
        self.directory = directory
        var loaded = State()
        if let data = try? Data(contentsOf: entriesURL), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            loaded.saved = saved
            loaded.table = Dictionary(saved.entries.compactMap { entry in entry.key.map { ($0.typeAndID, entry) } },
                                      uniquingKeysWith: { $1 })
        }
        if let data = try? Data(contentsOf: budgetURL), let budget = try? JSONDecoder().decode(Budget.self, from: data) {
            loaded.budget = budget
        }
        state.withLock { $0 = loaded }
    }

    var entriesURL: URL { directory.appending(path: "entries.json") }
    var budgetURL: URL { directory.appending(path: "budget.json") }
    var catalogURL: URL { directory.appending(path: BrickLink.Catalog.fileName) }

    // MARK: Reading

    public var entries: [BrickLink.SupplementEntry] { state.withLock { Array($0.table.values) } }
    public var count: Int { state.withLock { $0.table.count } }

    public func entry(_ key: BrickLink.ItemKey) -> BrickLink.SupplementEntry? {
        state.withLock { $0.table[key.typeAndID] }
    }

    /// Whether BrickLink recently said it has no such item, so asking again is a wasted call.
    public func isMissing(_ key: BrickLink.ItemKey) -> Bool {
        state.withLock { state in
            guard let date = state.saved.missing[key.typeAndID] else { return false }
            return date.timeIntervalSinceNow > -Self.missingLifetime
        }
    }

    // MARK: Writing

    /// Merges fetched entries (an entry without an inventory keeps the one it had) and items BrickLink doesn't
    /// have, saves them, and re-derives the attached catalog's supplement.
    public func store(_ entries: [BrickLink.SupplementEntry], missing: [BrickLink.ItemKey] = []) throws {
        try state.withLock { state in
            for var entry in entries {
                guard let key = entry.key?.typeAndID else { continue }
                if entry.parts == nil { entry.parts = state.table[key]?.parts }
                state.table[key] = entry
                state.saved.missing[key] = nil
            }
            for key in missing { state.saved.missing[key.typeAndID] = .now }
            state.saved.entries = state.table.values.sorted { ($0.typeID, $0.id) < ($1.typeID, $1.id) }
            state.saved.revision &+= 1
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try JSONEncoder().encode(state.saved).write(to: entriesURL, options: .atomic)
            if let catalog = state.catalog { try derive(for: catalog, entries: Array(state.table.values), revision: state.saved.revision) }
        }
    }

    /// Makes `catalog` see this supplement's items. Opens the derived file when it still matches, else rebuilds it.
    public func attach(to catalog: BrickLink.Catalog) {
        state.withLock { state in
            state.catalog = catalog
            if state.table.isEmpty { catalog.setSupplement(nil); return }
            if let existing = try? BrickLink.Catalog(contentsOf: catalogURL),
               existing.generationDate == catalog.generationDate, existing.latestChangelogID == state.saved.revision {
                catalog.setSupplement(existing)
            } else {
                do { try derive(for: catalog, entries: Array(state.table.values), revision: state.saved.revision) } catch { catalog.setSupplement(nil) }
            }
        }
    }

    private func derive(for catalog: BrickLink.Catalog, entries: [BrickLink.SupplementEntry], revision: UInt32) throws {
        let writer = try BrickLink.SupplementBuilder.writer(for: entries, base: catalog, revision: revision)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try writer.write(to: catalogURL)
        catalog.setSupplement(try BrickLink.Catalog(contentsOf: catalogURL))
    }

    // MARK: Daily call budget

    /// Calls made today (UTC) by whoever fills the supplement.
    public var callsToday: Int {
        state.withLock { $0.budget.day == Self.today ? $0.budget.calls : 0 }
    }

    /// Takes `count` calls from today's allowance of `limit`; `false` (taking nothing) when there aren't that many left.
    public func reserveCalls(_ count: Int, limit: Int) -> Bool {
        state.withLock { state in
            if state.budget.day != Self.today { state.budget = Budget(day: Self.today, calls: 0) }
            guard state.budget.calls + count <= limit else { return false }
            state.budget.calls += count
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? JSONEncoder().encode(state.budget).write(to: budgetURL, options: .atomic)
            return true
        }
    }

    private static var today: String {
        let c = Calendar(identifier: .gregorian).dateComponents(in: TimeZone(identifier: "UTC")!, from: .now)
        return "\(c.year!)-\(c.month!)-\(c.day!)"
    }
}

extension BrickLink {
    /// Derives the supplement's BKCT.
    enum SupplementBuilder {
        private struct Key: Hashable, Comparable {
            var code: UInt8
            var id: String

            static func < (a: Key, b: Key) -> Bool {
                a.code != b.code ? a.code < b.code : Array(a.id.utf8).lexicographicallyPrecedes(Array(b.id.utf8))
            }
        }

        private struct Draft {
            var item: CatalogItem
            var parts: [SupplementEntry.Part]
        }

        static func writer(for entries: [SupplementEntry], base: Catalog, revision: UInt32) throws -> CatalogWriter {
            var writer = CatalogWriter(generationDate: base.generationDate)
            writer.latestChangelogID = revision // the supplement's own revision, not a BrickLink changelog id
            writer.xmlWorkarounds = base.xmlWorkarounds
            writer.colors = base.colors
            writer.ldrawExtraColors = base.ldrawExtraColors
            writer.categories = base.categories
            writer.itemTypes = base.itemTypes

            func key(_ typeID: String, _ id: String) -> Key? {
                typeID.first.flatMap { base.itemType(id: $0) }.map { Key(code: $0.code, id: id) }
            }

            /// The base item's fields, which a supplement item of the same id keeps.
            func baseFields(_ typeID: Character, _ id: String) -> CatalogItem? {
                guard let item = base.ownItem(typeID: typeID, id: id) else { return nil }
                return CatalogItem(id: id, name: item.name, itemTypeIndex: item.itemTypeIndex,
                                   defaultColorIndex: item.defaultColorIndex, weight: item.weight,
                                   yearReleased: item.yearReleased, yearLastProduced: item.yearLastProduced,
                                   categoryIndexes: item.categoryIndexes.map(Int.init),
                                   knownColorIndexes: item.knownColorIndexes.map(Int.init))
            }

            var drafts: [Key: Draft] = [:]
            for entry in entries {
                guard let typeID = entry.typeID.first, let type = base.itemType(id: typeID),
                      let key = key(entry.typeID, entry.id) else { continue }
                var item = baseFields(typeID, entry.id)
                    ?? CatalogItem(id: entry.id, name: entry.name, itemTypeIndex: type.index)
                if !entry.name.isEmpty { item.name = entry.name }
                if entry.weight > 0 { item.weight = entry.weight }
                if let year = entry.yearReleased { item.yearReleased = year }
                if let category = entry.categoryID.flatMap({ base.category(id: $0) }) {
                    item.categoryIndexes = [category.index]
                }
                drafts[key] = Draft(item: item, parts: entry.parts ?? [])
            }
            // Inventory lines need an item in this file to point at: copy the base's.
            for entry in entries {
                for part in entry.parts ?? [] {
                    guard let typeID = part.typeID.first, let key = key(part.typeID, part.id), drafts[key] == nil,
                          let item = baseFields(typeID, part.id) else { continue }
                    drafts[key] = Draft(item: item, parts: [])
                }
            }

            let order = drafts.keys.sorted()
            let indexes = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
            for key in order {
                var draft = drafts[key]!
                draft.item.consistsOf = draft.parts.compactMap { part in
                    guard let partKey = Self.key(part, base: base), let itemIndex = indexes[partKey],
                          let color = base.color(id: part.colorID) else { return nil }
                    return ConsistsOf(quantity: part.quantity, itemIndex: itemIndex, colorIndex: color.index, isExtra: part.isExtra,
                                      isAlternate: part.isAlternate, alternateID: part.isAlternate ? part.matchNo & 0xff : 0,
                                      isCounterPart: part.isCounterPart)
                }
                try writer.append(draft.item)
            }
            return writer
        }

        private static func key(_ part: SupplementEntry.Part, base: Catalog) -> Key? {
            part.typeID.first.flatMap { base.itemType(id: $0) }.map { Key(code: $0.code, id: part.id) }
        }
    }
}
