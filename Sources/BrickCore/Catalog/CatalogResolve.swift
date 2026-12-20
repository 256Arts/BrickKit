import Foundation

extension BrickLink {
    /// How a raw reference was resolved.
    public enum ResolveResult: Sendable {
        /// Matched as written.
        case direct
        /// Needed a renumbering (changelog) or a name/case-insensitive lookup.
        case changelog
        /// Item or color (or both) couldn't be matched.
        case failed
    }

    /// The state of the catalog a reference was written against, which decides which changelog entries are
    /// news to it.
    public enum ChangelogSnapshot: Hashable, Sendable {
        /// The newest changelog entry the writer had seen.
        case changelogID(UInt32)
        /// When the reference was written.
        case date(Date)
        /// Unknown: every entry may apply.
        case unknown

        /// A changelog id wins over a date; 0 means "not recorded".
        public init(changelogID: UInt32 = 0, date: Date? = nil) {
            if changelogID != 0 { self = .changelogID(changelogID) } else if let date { self = .date(date) } else { self = .unknown }
        }

        func isNewer(id: UInt32, date entryDate: @autoclosure () -> Date) -> Bool {
            switch self {
            case let .changelogID(seen): id > seen
            case let .date(date): entryDate() > date
            case .unknown: true
            }
        }
    }

    /// What `Catalog.resolution(of:)` found for each half of a raw reference.
    public struct Resolution: Sendable {
        public var item: Item?
        public var color: ColorChoice?
        /// Whether a changelog entry or a name lookup was needed.
        public var itemWasCorrected = false
        public var colorWasCorrected = false

        public var result: ResolveResult {
            guard item != nil, color != nil else { return .failed }
            return itemWasCorrected || colorWasCorrected ? .changelog : .direct
        }

        /// The reference both halves make, or `raw` unchanged when either half failed.
        public func reference(keeping raw: RawReference) -> Reference {
            if let item, let color { .resolved(item, color) } else { .unresolved(raw) }
        }
    }
}

extension BrickLink.Catalog {
    /// Matches a raw reference to the catalog, following BrickLink's renumberings.
    ///
    /// A failed half leaves the whole reference unresolved, holding `raw` as given.
    /// - Parameters:
    ///   - snapshot: Which changelog entries the writer already knew.
    ///   - allowsAnyColor: Wanted lists and Build inventories leave the color out when any will do; for a
    ///     colored item type that becomes `.any` instead of a failure.
    public func resolve(_ raw: BrickLink.RawReference, asOf snapshot: BrickLink.ChangelogSnapshot = .unknown,
                        allowsAnyColor: Bool = false) -> BrickLink.Reference {
        resolution(of: raw, asOf: snapshot, allowsAnyColor: allowsAnyColor).reference(keeping: raw)
    }

    public func resolution(of raw: BrickLink.RawReference, asOf snapshot: BrickLink.ChangelogSnapshot = .unknown,
                           allowsAnyColor: Bool = false) -> BrickLink.Resolution {
        var resolution = BrickLink.Resolution()
        guard raw.sourceCatalog == nil else { return resolution }
        (resolution.item, resolution.itemWasCorrected) = resolveItem(raw, snapshot) ?? (nil, false)
        (resolution.color, resolution.colorWasCorrected) = resolveColor(raw, item: resolution.item, snapshot, allowsAnyColor) ?? (nil, false)
        return resolution
    }

    // MARK: Items

    private func resolveItem(_ raw: BrickLink.RawReference, _ snapshot: BrickLink.ChangelogSnapshot) -> (BrickLink.Item?, Bool)? {
        if let type = raw.itemTypeID {
            let key = String(type) + raw.itemID
            let found = followChanges(from: key, snapshot,
                                      exists: { item(typeID: type, id: String($0.dropFirst())) != nil },
                                      successors: { itemChanges(fromItemTypeAndID: $0).map { ($0.id, $0.date, $0.toItemTypeAndID) } })
            if let found, let item = self.item(typeID: type, id: String(found.dropFirst())) {
                return (item, found != key)
            }
        }
        let byName = raw.itemName.isEmpty ? nil : uniqueItem(raw.itemTypeID) { $0.name.caseInsensitiveCompare(raw.itemName) == .orderedSame }
        let byID = raw.itemID.isEmpty ? nil : uniqueItem(raw.itemTypeID) { $0.id.caseInsensitiveCompare(raw.itemID) == .orderedSame }
        return (byName ?? byID).map { ($0, true) }
    }

    /// The only item (of `type`, any type when the source named none) passing `test`; nil for none or several.
    private func uniqueItem(_ type: Character?, where test: (BrickLink.Item) -> Bool) -> BrickLink.Item? {
        var match: BrickLink.Item?
        for item in items where (type == nil || item.itemTypeID == type) && test(item) {
            if match != nil { return nil }
            match = item
        }
        return match
    }

    // MARK: Colors

    private func resolveColor(_ raw: BrickLink.RawReference, item: BrickLink.Item?, _ snapshot: BrickLink.ChangelogSnapshot,
                              _ allowsAnyColor: Bool) -> (BrickLink.ColorChoice, Bool)? {
        // "Not applicable" on a colored part is how files without a color look; wanted lots read it as any.
        let unspecified = raw.colorName.isEmpty && (raw.colorID == BrickLink.Color.invalidID || raw.colorID == 0)
        if unspecified, allowsAnyColor, item?.itemType?.hasColors == true { return (.any, false) }
        if raw.colorID != BrickLink.Color.invalidID {
            let found = followChanges(from: raw.colorID, snapshot,
                                      exists: { color(id: $0) != nil },
                                      successors: { from in colorChangelog.filter { $0.fromColorID == from }.map { ($0.id, $0.date, $0.toColorID) } })
            if let found, let color = color(id: found) { return (.color(color), found != raw.colorID) }
        }
        if item?.itemType?.hasColors == false { return color(id: 0).map { (.color($0), false) } }
        let name = raw.colorName.lowercased()
        if !name.isEmpty, let color = self.colors.first(where: { $0.name.lowercased() == name }) { return (.color(color), true) }
        return nil
    }

    // MARK: Changelog walking

    /// The last existing key on the changelog chain starting at `start`, or `start` itself when it exists
    /// and nothing newer applies. The changelog is replayed in order: each hop takes the oldest entry after
    /// the previous one (the next thing that happened to that key), so A → B then B → C ends at C, and ids
    /// only grow, so cycles end. The first hop skips entries the snapshot already knew; if that finds
    /// nothing for a key that's gone, the writer was out of date, so the whole changelog is replayed.
    private func followChanges<Key: Equatable>(from start: Key, _ snapshot: BrickLink.ChangelogSnapshot,
                                               exists: (Key) -> Bool,
                                               successors: (Key) -> [(id: UInt32, date: Date, to: Key)]) -> Key? {
        func replay(_ snapshot: BrickLink.ChangelogSnapshot) -> Key? {
            var current = start, best: Key? = exists(start) ? start : nil, lastID: UInt32?
            while let next = successors(current)
                .filter({ entry in lastID.map { entry.id > $0 } ?? snapshot.isNewer(id: entry.id, date: entry.date) })
                .min(by: { $0.id < $1.id }) {
                (current, lastID) = (next.to, next.id)
                if exists(current) { best = current }
            }
            return best
        }
        return replay(snapshot) ?? replay(.unknown)
    }
}
