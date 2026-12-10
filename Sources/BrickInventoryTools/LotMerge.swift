import BrickCore
import Foundation

extension BrickLink {
    /// How one field of a lot takes in the value of a lot merged into it.
    public enum MergeMode: Hashable, Sendable, CaseIterable {
        /// The receiving lot's value stays.
        case ignore
        /// The incoming lot's value replaces it (when the incoming lot has one).
        case copy
        /// The incoming value fills in where the receiving lot has none (0 or empty). Dates keep the earliest
        /// added and the latest sold.
        case merge
        /// The two are averaged, weighted by each lot's quantity.
        case mergeAverage
        /// Tags of the incoming text that are missing are appended (see `FieldMergeModes.separator`).
        case mergeText

        /// From keeping the receiving value to combining the most; `FieldMergeModes(_:)` steps down this order.
        var strength: Int {
            switch self {
            case .ignore: 0
            case .copy: 1
            case .merge: 2
            case .mergeAverage: 3
            case .mergeText: 4
            }
        }
    }

    /// Per-field merge choices for consolidating lots, adding lots into existing ones, or copying fields
    /// between documents. Fields without an entry keep the receiving lot's value; quantities are added by the
    /// caller, not here.
    public struct FieldMergeModes: Hashable, Sendable {
        /// Only modes the field supports (`possibleModes(for:)`); never `.ignore`.
        public var modes: [LotField: MergeMode]
        /// Joins tags for `.mergeText`.
        public var separator = BrickLink.Lot.defaultTagSeparator
        /// Rounds averaged prices; `nil` keeps them exact.
        public var rounding: PricingStrategy.Rounding?
        /// The currency of averaged prices (for `rounding`).
        public var currencyCode = "USD"

        /// Takes the given choices, dropping any the field doesn't support.
        public init(_ modes: [LotField: MergeMode] = [:]) {
            self.modes = modes.filter { field, mode in MergeRule.rule(for: field)?.modes.contains(mode) ?? false }
        }

        /// One choice for every field: the strongest mode the field supports, up to `mode` (`.mergeText` gives
        /// prices `.mergeAverage` and flags `.copy`). `.ignore` = no entries.
        public init(_ mode: MergeMode) {
            modes = MergeRule.table.compactMapValues { rule in
                rule.modes.filter { $0.strength <= mode.strength }.max { $0.strength < $1.strength }
            }
        }

        public var isEmpty: Bool { modes.isEmpty }

        /// The choice for one field; `.ignore` without one. Setting an unsupported mode removes the entry.
        public subscript(field: LotField) -> MergeMode {
            get { modes[field] ?? .ignore }
            set { modes[field] = Self.possibleModes(for: field).contains(newValue) ? newValue : nil }
        }

        /// The modes a field can be merged with, besides keeping the receiving value (`.ignore`). Empty for fields
        /// that can't be merged.
        public static func possibleModes(for field: LotField) -> [MergeMode] {
            MergeRule.rule(for: field)?.modes ?? []
        }
    }

    /// What a mergeable field supports and how each supported mode is carried out.
    struct MergeRule: Sendable {
        let modes: [MergeMode]
        let apply: @Sendable (_ target: inout Lot, _ source: Lot, _ mode: MergeMode, _ context: FieldMergeModes) -> Void

        static func rule(for field: LotField) -> MergeRule? { table[field] }

        static let table: [LotField: MergeRule] = [
            .price: money(\.price),
            .cost: money(\.cost),
            .tierP1: money(\.tierPrices[0].price),
            .tierP2: money(\.tierPrices[1].price),
            .tierP3: money(\.tierPrices[2].price),
            .tierQ1: replace(\.tierPrices[0].quantity, unset: 0),
            .tierQ2: replace(\.tierPrices[1].quantity, unset: 0),
            .tierQ3: replace(\.tierPrices[2].quantity, unset: 0),
            .bulk: replace(\.bulkQuantity, unset: 1, fills: true),
            .sale: replace(\.sale, unset: 0, fills: true),
            .retain: replace(\.retain, unset: false),
            .stockroom: replace(\.stockroom, unset: .none),
            .reserved: replace(\.reserved, unset: "", fills: true),
            .remarks: tags(\.remarks),
            .comments: tags(\.comments),
            .weight: MergeRule(modes: [.copy, .mergeAverage]) { target, source, mode, _ in
                guard source.hasCustomWeight else { return }
                target.customWeight = mode == .copy || !target.hasCustomWeight ? source.customWeight
                    : weightedAverage(target.customWeight, target.quantity, source.customWeight, source.quantity)
            },
            .marker: MergeRule(modes: [.copy]) { target, source, _, _ in
                guard source.isMarked else { return }
                target.markerText = source.markerText
                target.markerColor = source.markerColor
            },
            .dateAdded: date(\.dateAdded, keepLater: false),
            .dateLastSold: date(\.dateLastSold, keepLater: true),
        ]

        /// Copy, fill in, or a quantity-weighted average (rounded with the context's rounding). A zero price counts
        /// as unset.
        private static func money(_ path: WritableKeyPath<Lot, Double> & Sendable) -> MergeRule {
            MergeRule(modes: [.copy, .merge, .mergeAverage]) { target, source, mode, context in
                let incoming = source[keyPath: path], current = target[keyPath: path]
                guard incoming != 0, mode != .merge || current == 0 else { return }
                guard mode == .mergeAverage, current != 0 else { target[keyPath: path] = incoming; return }
                var average = weightedAverage(current, target.quantity, incoming, source.quantity)
                if let rounding = context.rounding { average = rounding.round(average, currencyCode: context.currencyCode) }
                target[keyPath: path] = average
            }
        }

        /// Copy (and with `fills`, fill in), skipping an incoming value that is just the default.
        private static func replace<V: Equatable & Sendable>(_ path: WritableKeyPath<Lot, V> & Sendable, unset: V,
                                                             fills: Bool = false) -> MergeRule {
            MergeRule(modes: fills ? [.copy, .merge] : [.copy]) { target, source, mode, _ in
                let incoming = source[keyPath: path]
                guard incoming != unset, mode != .merge || target[keyPath: path] == unset else { return }
                target[keyPath: path] = incoming
            }
        }

        /// Copy, fill in, or append the missing tags.
        private static func tags(_ path: WritableKeyPath<Lot, String> & Sendable) -> MergeRule {
            MergeRule(modes: [.copy, .merge, .mergeText]) { target, source, mode, context in
                let incoming = source[keyPath: path]
                guard !incoming.isEmpty, mode != .merge || target[keyPath: path].isEmpty else { return }
                if mode != .mergeText {
                    target[keyPath: path] = incoming
                } else if let joined = Lot.mergeTags(incoming, into: target[keyPath: path], separator: context.separator) {
                    target[keyPath: path] = joined
                }
            }
        }

        /// Copy, or keep whichever date is earlier (`keepLater: false`) or later.
        private static func date(_ path: WritableKeyPath<Lot, Date?> & Sendable, keepLater: Bool) -> MergeRule {
            MergeRule(modes: [.copy, .merge]) { target, source, mode, _ in
                guard let incoming = source[keyPath: path] else { return }
                guard mode == .merge, let current = target[keyPath: path] else { target[keyPath: path] = incoming; return }
                target[keyPath: path] = keepLater ? max(current, incoming) : min(current, incoming)
            }
        }

        private static func weightedAverage(_ a: Double, _ aCount: Int, _ b: Double, _ bCount: Int) -> Double {
            let wa = Double(abs(aCount)), wb = Double(abs(bCount))
            return wa + wb == 0 ? (a + b) / 2 : (a * wa + b * wb) / (wa + wb)
        }
    }
}

extension BrickLink.Lot {
    /// Whether `other` is a different lot of the same stock, so the two can become one: the same item, color,
    /// condition and sub-condition, and both excluded or both counted (extras merge with included lots). Items
    /// compare by BrickLink id so unresolved lots can match too.
    public func canBeMerged(with other: BrickLink.Lot) -> Bool {
        id != other.id && !itemID.isEmpty
            && itemTypeID == other.itemTypeID && itemID == other.itemID
            && colorID == other.colorID
            && condition == other.condition && subCondition == other.subCondition
            && (status == .exclude) == (other.status == .exclude)
    }

    /// Takes in `other`'s values field by field as `modes` says (quantities are left to the caller). Returns
    /// whether anything changed.
    @discardableResult
    public mutating func merge(_ other: BrickLink.Lot, modes: BrickLink.FieldMergeModes) -> Bool {
        let before = self
        for (field, mode) in modes.modes where mode != .ignore {
            guard let rule = BrickLink.MergeRule.rule(for: field), rule.modes.contains(mode) else { continue }
            rule.apply(&self, other, mode, modes)
        }
        return self != before
    }

    /// What consolidation joins remarks and comments with unless told otherwise.
    public static let defaultTagSeparator = ", "

    /// `MergeText`: adds the tags of `tags` missing from `text`, joined by `separator`. `nil` = nothing to change.
    static func mergeTags(_ tags: String, into text: String, separator: String = " ") -> String? {
        let existing = Self.tags(in: text, separator: separator)
        let missing = Self.tags(in: tags, separator: separator).filter { !existing.contains($0) }
        guard !missing.isEmpty else { return nil }
        return (existing + missing).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            .joined(separator: separator)
    }

    /// The tags in `text`: split by `separator` (ignoring the whitespace around it; any whitespace if it's only
    /// whitespace), trimmed, empty ones dropped.
    public static func tags(in text: String, separator: String) -> [String] {
        let trimmed = separator.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts: [Substring] = trimmed.isEmpty ? text.split(whereSeparator: \.isWhitespace) : text.split(separator: trimmed)
        return parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// The storage locations in the remarks: a consolidated lot can be in several ("A01, B02").
    public func locations(separator: String = defaultTagSeparator) -> [String] {
        Self.tags(in: remarks, separator: separator).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    /// Renames one of the lot's `locations` in its remarks (merging with `newName` if it's already there), joined with
    /// `separator`. Returns whether the remarks changed.
    @discardableResult
    public mutating func renameLocation(_ location: String, to newName: String, separator: String = defaultTagSeparator) -> Bool {
        let locations = locations(separator: separator)
        guard locations.contains(location), location != newName else { return false }
        remarks = locations.map { $0 == location ? newName : $0 }
            .reduce(into: [String]()) { if !$1.isEmpty, !$0.contains($1) { $0.append($1) } }
            .joined(separator: separator)
        return true
    }

    /// Moves the lot to `destination` ("" = no location): from `source` if it's one of its `locations` (keeping the
    /// others), else out of all of them. Returns whether the remarks changed.
    @discardableResult
    public mutating func moveLocation(from source: String?, to destination: String,
                                      separator: String = defaultTagSeparator) -> Bool {
        let locations = locations(separator: separator)
        let moved = (source.map { !$0.isEmpty && locations.contains($0) } ?? false
            ? locations.map { $0 == source ? destination : $0 } : [destination])
            .reduce(into: [String]()) { if !$1.isEmpty, !$0.contains($1) { $0.append($1) } }
        guard moved != locations else { return false }
        remarks = moved.joined(separator: separator)
        return true
    }


    /// `text` without any standalone occurrence of `tag` (one not inside a longer word), tidied so no doubled
    /// spaces or dangling separators are left behind.
    static func removeTag(_ tag: String, from text: String) -> String {
        let needle = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return text }
        var remaining = Substring(text)
        var kept = ""
        while let hit = remaining.range(of: needle) {
            if remaining.isStandalone(hit, in: text) {
                kept += remaining[..<hit.lowerBound]
            } else {
                kept += remaining[..<hit.upperBound]
            }
            remaining = remaining[hit.upperBound...]
        }
        kept += remaining
        return kept == text ? text : Self.tidied(kept)
    }

    /// Collapses whitespace and removes separators that no longer separate anything.
    private static func tidied(_ text: String) -> String {
        var result = text.replacing(/[ \t]+/, with: " ")
        result = result.replacing(/\s+([,;|])/) { String($0.output.1) }
        result = result.replacing(/([,;|])(?:\s*[,;|])+/) { String($0.output.1) }
        return result.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n,;|"))
    }
}

private extension Substring {
    /// Whether the characters on both sides of `range` (looked up in the whole `text`) aren't letters or digits.
    func isStandalone(_ range: Range<Index>, in text: String) -> Bool {
        func isWordCharacter(_ c: Character) -> Bool { c.isLetter || c.isNumber }
        let before = range.lowerBound > text.startIndex ? text[text.index(before: range.lowerBound)] : nil
        let after = range.upperBound < text.endIndex ? text[range.upperBound] : nil
        return !(before.map(isWordCharacter) ?? false) && !(after.map(isWordCharacter) ?? false)
    }
}
