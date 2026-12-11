import BrickCore
import Foundation

extension BrickLink {
    /// What happens to one field when a lot takes in another lot of the same stock. The value kept is the
    /// receiving lot's ("target"); the other lot's is "incoming". A field is *empty* when it still has a new lot's
    /// value (no price, no remarks, no date…); an empty value is never treated as information.
    public enum MergeMode: String, Hashable, Sendable, CaseIterable, Codable {
        /// The target keeps its value.
        case keep
        /// The incoming value wins, unless it's empty.
        case replace
        /// The incoming value is used only where the target's is empty.
        case fillEmpty
        /// The quantity-weighted mean of both values (empty values don't count).
        case average
        /// The smaller value; the earlier date.
        case lowest
        /// The larger value; the later date.
        case highest
        /// Both lists of tags, without repeats.
        case combine

        public var title: String {
            switch self {
            case .keep: String(localized: "Keep")
            case .replace: String(localized: "Replace")
            case .fillEmpty: String(localized: "Fill If Empty")
            case .average: String(localized: "Average")
            case .lowest: String(localized: "Lowest")
            case .highest: String(localized: "Highest")
            case .combine: String(localized: "Combine")
            }
        }

        /// The title for a field of `kind` ("Earliest"/"Latest" for dates).
        public func title(for kind: MergeKind) -> String {
            switch (self, kind) {
            case (.lowest, .date): String(localized: "Earliest")
            case (.highest, .date): String(localized: "Latest")
            default: title
            }
        }
    }

    /// The kind of value a mergeable field holds, which decides the modes it offers.
    public enum MergeKind: Hashable, Sendable {
        /// Money or a per-unit measure: can be averaged.
        case amount
        /// A whole number that isn't an item count (bulk, sale percent, tier quantities).
        case count
        case date
        case text
        /// Text that holds a list of tags (remarks, comments).
        case tags
        /// On or off; on counts as a value, so replacing can only turn it on.
        case flag
        /// One of a set of values (stockroom, marker).
        case choice

        public var supportedModes: [MergeMode] {
            switch self {
            case .amount: [.keep, .replace, .fillEmpty, .average, .lowest, .highest]
            case .count, .date: [.keep, .replace, .fillEmpty, .lowest, .highest]
            case .tags: [.keep, .replace, .fillEmpty, .combine]
            case .text, .choice: [.keep, .replace, .fillEmpty]
            // Filling an empty flag and replacing with a set one both mean "on if either is on".
            case .flag: [.keep, .replace]
            }
        }

        /// The mode that loses the least when combining: averages, tag unions, otherwise filling gaps.
        public var combiningMode: MergeMode {
            switch self {
            case .amount: .average
            case .tags: .combine
            case .flag: .replace
            case .count, .date, .text, .choice: .fillEmpty
            }
        }
    }

    /// A per-field choice of `MergeMode`, used whenever lots are combined (consolidating, adding with
    /// consolidation, copying fields). Item counts (`quantity`, `have`) are not fields here: the edit that
    /// combines lots adds them up. Fields that make up `Lot.MatchKey` are equal by definition, and identity
    /// (`lotID`) always stays with the receiving lot.
    public struct MergePolicy: Hashable, Sendable {
        /// The non-`keep` modes; unsupported choices are dropped.
        public private(set) var modes: [LotField: MergeMode] = [:]
        /// Rounds averaged money (not weights) in `currencyCode`; `nil` keeps full precision.
        public var rounding: PricingStrategy.Rounding?
        public var currencyCode = "USD"
        /// Joins and splits the tags of remarks and comments when they're combined.
        public var tagSeparator = Lot.tagSeparator

        /// Every field keeps the target's value, apart from `modes`.
        public init(_ modes: [LotField: MergeMode] = [:]) {
            for (field, mode) in modes { self[field] = mode }
        }

        /// `mode` for every field that supports it; the rest keep the target's value.
        public init(everyField mode: MergeMode) {
            for field in Self.fields { self[field] = mode }
        }

        /// Each field's least lossy mode (`MergeKind.combiningMode`).
        public static var combining: MergePolicy {
            var policy = MergePolicy()
            for field in fields { policy[field] = kind(of: field)!.combiningMode }
            return policy
        }

        public subscript(field: LotField) -> MergeMode {
            get { modes[field] ?? .keep }
            set {
                guard newValue != .keep, Self.supportedModes(for: field).contains(newValue) else {
                    modes[field] = nil
                    return
                }
                modes[field] = newValue
            }
        }

        /// The fields a policy can combine, in table order.
        public static let fields: [LotField] = LotField.allCases.filter { accessor($0) != nil }

        public static func kind(of field: LotField) -> MergeKind? { accessor(field)?.kind }

        /// The modes `field` offers (empty for fields that aren't merged).
        public static func supportedModes(for field: LotField) -> [MergeMode] { kind(of: field)?.supportedModes ?? [] }

        // MARK: Field access

        /// Reads and combines one field. The kind follows from the stored value's type.
        struct Accessor {
            let kind: MergeKind
            let apply: @Sendable (inout Lot, Lot, MergeMode, MergePolicy) -> Void
        }

        static func accessor(_ field: LotField) -> Accessor? {
            switch field {
            case .price: .init(\.price, roundsMoney: true)
            case .cost: .init(\.cost, roundsMoney: true)
            case .tierP1: .init(\.tierPrices.first.price, roundsMoney: true)
            case .tierP2: .init(\.tierPrices.second.price, roundsMoney: true)
            case .tierP3: .init(\.tierPrices.third.price, roundsMoney: true)
            case .weight: .init(\.customWeight, roundsMoney: false)
            case .bulk: .init(\.bulkQuantity, kind: .count, less: <)
            case .sale: .init(\.sale, kind: .count, less: <)
            case .tierQ1: .init(\.tierPrices.first.quantity, kind: .count, less: <)
            case .tierQ2: .init(\.tierPrices.second.quantity, kind: .count, less: <)
            case .tierQ3: .init(\.tierPrices.third.quantity, kind: .count, less: <)
            case .dateAdded: .init(\.dateAdded, kind: .date, less: earlier)
            case .dateLastSold: .init(\.dateLastSold, kind: .date, less: earlier)
            case .remarks: .init(tags: \.remarks)
            case .comments: .init(tags: \.comments)
            case .reserved: .init(\.reserved, kind: .text)
            case .retain: .init(\.retain, kind: .flag)
            case .stockroom: .init(\.stockroom)
            case .marker: .init(\.marker)
            default: nil
            }
        }
    }
}

extension BrickLink.Lot {
    /// Takes `incoming`'s fields into this lot per `policy`. Quantities are left alone (add them yourself after
    /// merging: averages weigh both lots' current quantities). Returns whether anything changed.
    @discardableResult
    public mutating func merge(_ incoming: BrickLink.Lot, policy: BrickLink.MergePolicy) -> Bool {
        let before = self
        for (field, mode) in policy.modes {
            BrickLink.MergePolicy.accessor(field)?.apply(&self, incoming, mode, policy)
        }
        return self != before
    }

    /// The marker as one value, so text and color move together.
    struct Marker: Equatable, Sendable {
        var text: String
        var color: BrickLink.RGBA?
    }

    var marker: Marker {
        get { Marker(text: markerText, color: markerColor) }
        set { (markerText, markerColor) = (newValue.text, newValue.color) }
    }

    /// A lot with nothing set: the reference for "empty" field values.
    static let blank = BrickLink.Lot()
}

// MARK: - Combining values

private typealias Lot = BrickLink.Lot
private typealias Accessor = BrickLink.MergePolicy.Accessor

/// The value to keep for the modes every kind shares; `nil` for modes the caller handles.
private func shared<V: Equatable>(_ target: V, _ incoming: V, empty: V, _ mode: BrickLink.MergeMode) -> V? {
    switch mode {
    case .keep: target
    case .replace: incoming == empty ? target : incoming
    case .fillEmpty: target == empty ? incoming : target
    default: nil
    }
}

/// Date order for `lowest`/`highest` (only called with two dates).
private func earlier(_ a: Date?, _ b: Date?) -> Bool { (a ?? .distantPast) < (b ?? .distantPast) }

extension BrickLink.MergePolicy.Accessor {
    /// The shared modes, then `lowest`/`highest` for values ordered by `less`, then `other` for the rest.
    fileprivate init<V: Equatable & Sendable>(_ keyPath: WritableKeyPath<Lot, V> & Sendable, kind: BrickLink.MergeKind = .choice,
                                              less: (@Sendable (V, V) -> Bool)? = nil,
                                              other: (@Sendable (inout Lot, Lot, BrickLink.MergeMode, BrickLink.MergePolicy) -> Void)? = nil) {
        let empty = Lot.blank[keyPath: keyPath]
        self.init(kind: kind) { lot, incoming, mode, policy in
            let (a, b) = (lot[keyPath: keyPath], incoming[keyPath: keyPath])
            if let value = shared(a, b, empty: empty, mode) {
                lot[keyPath: keyPath] = value
            } else if let less, mode == .lowest || mode == .highest {
                // The smaller or larger of the non-empty values.
                lot[keyPath: keyPath] = a == empty ? b : b == empty ? a : less(a, b) == (mode == .lowest) ? a : b
            } else {
                other?(&lot, incoming, mode, policy)
            }
        }
    }

    /// Money and per-unit measures.
    fileprivate init(_ keyPath: WritableKeyPath<Lot, Double> & Sendable, roundsMoney: Bool) {
        let empty = Lot.blank[keyPath: keyPath]
        self.init(keyPath, kind: .amount, less: { $0 < $1 }) { lot, other, mode, policy in
            let (a, b) = (lot[keyPath: keyPath], other[keyPath: keyPath])
            guard mode == .average else { return }
            guard a != empty, b != empty else { return lot[keyPath: keyPath] = a == empty ? b : a }
            let (wa, wb) = (Double(lot.quantity.magnitude), Double(other.quantity.magnitude))
            let mean = wa + wb > 0 ? (a * wa + b * wb) / (wa + wb) : (a + b) / 2
            lot[keyPath: keyPath] = roundsMoney ? policy.rounding.map { $0.round(mean, currencyCode: policy.currencyCode) } ?? mean : mean
        }
    }

    fileprivate init(tags keyPath: WritableKeyPath<Lot, String> & Sendable) {
        self.init(keyPath, kind: .tags, other: { lot, other, mode, policy in
            if mode == .combine,
               let merged = Lot.mergeTags(other[keyPath: keyPath], into: lot[keyPath: keyPath], separator: policy.tagSeparator) {
                lot[keyPath: keyPath] = merged
            }
        })
    }
}
