import BrickCore
import Foundation

extension BrickLink {
    public enum ResolveResult: Sendable {
        /// Item and color matched as stored.
        case direct
        /// Both matched, at least one after a fix-up (changelog, name or id case); saving writes the new reference.
        case changelog
        /// The item or color is still unknown; `Lot.incomplete` keeps the raw references.
        case failed
    }

    /// Item and color are matched independently; `nil` = no match. `…Fixed` = not matched as stored.
    public struct Resolution: Sendable {
        public var item: Item?, itemFixed = false
        public var color: Color?, colorFixed = false

        public var result: ResolveResult {
            guard item != nil, color != nil else { return .failed }
            return itemFixed || colorFixed ? .changelog : .direct
        }
    }

    /// Changelog entries a document hasn't seen: newer than its changelog id, else than its creation day.
    struct Cutoff {
        var id: UInt32 = 0, day: UInt32 = 0
        func admits(_ id: UInt32, _ day: UInt32) -> Bool { id > self.id && day > self.day }
    }
}

extension BrickLink.Catalog {
    /// Sets `lot.item` / `lot.color` for each raw reference in `lot.incomplete` that matches; `incomplete`
    /// clears only when both do, otherwise it stays as it was so the references survive a save.
    @discardableResult
    public func resolve(_ lot: inout BrickLink.Lot, changelogID: UInt32 = 0, creationDate: Date? = nil) -> BrickLink.ResolveResult {
        guard let raw = lot.incomplete else { return .direct }
        let r = resolution(of: raw, changelogID: changelogID, creationDate: creationDate)
        if let item = r.item { lot.item = item }
        if let color = r.color { lot.color = color }
        return r.result
    }

    public func resolution(of raw: BrickLink.Incomplete, changelogID: UInt32 = 0, creationDate: Date? = nil) -> BrickLink.Resolution {
        var cutoff: BrickLink.Cutoff? // nil: no way to tell what the document saw, so take its ids as current
        if changelogID != 0 {
            cutoff = .init(id: changelogID)
        } else if let creationDate {
            cutoff = .init(day: UInt32(clamping: Int((creationDate.timeIntervalSince1970 / 86_400).rounded(.down)) + 2_440_588))
        }
        var r = BrickLink.Resolution()

        if let type = raw.itemTypeID, !raw.itemID.isEmpty {
            (r.item, r.itemFixed) = match(String(type) + raw.itemID, cutoff: cutoff, follow: nextItemKey) {
                item(typeID: $0.first!, id: String($0.dropFirst()))
            }
        }
        if r.item == nil, let found = uniqueItem(raw.itemTypeID, named: raw.itemName) ?? uniqueItem(raw.itemTypeID, id: raw.itemID) {
            (r.item, r.itemFixed) = (found, true)
        }

        if raw.colorID != BrickLink.Color.invalidID {
            (r.color, r.colorFixed) = match(raw.colorID, cutoff: cutoff, follow: nextColorID) { color(id: $0) }
        }
        if r.color == nil, !raw.colorName.isEmpty,
           let found = colors.first(where: { $0.name.caseInsensitiveCompare(raw.colorName) == .orderedSame }) {
            (r.color, r.colorFixed) = (found, true)
        }
        // No color reference at all is fine for an item that doesn't come in colors.
        if r.color == nil, raw.colorID == BrickLink.Color.invalidID, raw.colorName.isEmpty, r.item?.itemType?.hasColors == false {
            r.color = color(id: 0)
        }
        return r
    }

    /// Follows the changelog past `cutoff`; if that lands nowhere, the full changelog (a vanished id can only
    /// have become what BrickLink logged, however old the entry); then the stored key itself.
    func match<Key: Equatable, Value>(_ stored: Key, cutoff: BrickLink.Cutoff?, follow next: (Key, BrickLink.Cutoff) -> (Key, UInt32)?,
                                      lookup: (Key) -> Value?) -> (Value?, Bool) {
        func chain(from cutoff: BrickLink.Cutoff) -> Key {
            var key = stored, cutoff = cutoff
            while let (to, id) = next(key, cutoff) { (key, cutoff.id) = (to, id) } // ids only grow, so cycles end
            return key
        }
        for key in [cutoff.map(chain) ?? stored, chain(from: .init()), stored] {
            if let value = lookup(key) { return (value, key != stored) }
        }
        return (nil, false)
    }

    /// The oldest admitted entry leaving `key`; the item changelog is sorted by (from bytes, id).
    func nextItemKey(_ key: String, _ cutoff: BrickLink.Cutoff) -> (String, UInt32)? {
        var low = 0, high = itemChangelog.count
        while low < high {
            let mid = (low + high) / 2
            if itemChangelog[mid].fromItemTypeAndID.utf8.lexicographicallyPrecedes(key.utf8) { low = mid + 1 } else { high = mid }
        }
        let entry = itemChangelog[low...].prefix { $0.fromItemTypeAndID == key }.first { cutoff.admits($0.id, $0.julianDay) }
        return entry.map { ($0.toItemTypeAndID, $0.id) }
    }

    func nextColorID(_ id: UInt32, _ cutoff: BrickLink.Cutoff) -> (UInt32, UInt32)? {
        let entry = colorChangelog.filter { $0.fromColorID == id && cutoff.admits($0.id, $0.julianDay) }.min { $0.id < $1.id }
        return entry.map { ($0.toColorID, $0.id) }
    }

    func uniqueItem(_ type: Character?, named name: String) -> BrickLink.Item? {
        name.isEmpty ? nil : uniqueItem(type) { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    func uniqueItem(_ type: Character?, id: String) -> BrickLink.Item? {
        id.isEmpty ? nil : uniqueItem(type) { $0.id.caseInsensitiveCompare(id) == .orderedSame }
    }

    /// The only item (of `type`, if known) passing `test`; nil for none or several.
    func uniqueItem(_ type: Character?, where test: (BrickLink.Item) -> Bool) -> BrickLink.Item? {
        var match: BrickLink.Item?
        for item in items where (type == nil || item.itemTypeID == type) && test(item) {
            if match != nil { return nil }
            match = item
        }
        return match
    }
}
