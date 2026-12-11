import BrickCore
import Foundation

// Shared pieces of the inventory file formats (`.bsx`, BrickLink XML, CSV): each format is a table of
// fields, and every table reads into a `LotDraft` and spells values with `FieldText`.

extension BrickLink {
    /// How many lots of a file couldn't be matched to the catalog, or only through a renumbering.
    public struct ParseReport: Hashable, Sendable {
        /// Lots whose item or color isn't in the catalog (they stay unresolved).
        public var invalidLotCount = 0
        /// Lots matched through the changelog or by name.
        public var fixedLotCount = 0

        public init() {}

        public mutating func count(_ result: ResolveResult) {
            switch result {
            case .direct: break
            case .changelog: fixedLotCount += 1
            case .failed: invalidLotCount += 1
            }
        }
    }

    /// Why a document couldn't be read as an inventory.
    public enum InventoryFormatError: Error, CustomStringConvertible, Sendable {
        /// A `.bsx` document's root element isn't `BrickStoreXML` (or the older `BrickStockXML`).
        case notBrickStoreXML(root: String)
        /// A `.bsx` document without an `Inventory` element.
        case missingInventory
        /// A BrickLink XML document whose root isn't the one the source expects.
        case notBrickLinkXML(root: String, expected: String)
        /// A BrickLink XML document whose items name more than one `BASECURRENCYCODE`.
        case multipleCurrencies

        public var description: String {
            switch self {
            case let .notBrickStoreXML(root):
                String(localized: "This isn’t a .bsx file: the document starts with <\(root)>.")
            case .missingInventory:
                String(localized: "This .bsx file has no inventory.")
            case .multipleCurrencies:
                String(localized: "This BrickLink XML mixes currencies, which an inventory can’t hold.")
            case let .notBrickLinkXML(root, expected):
                String(localized: "This isn’t BrickLink XML of the expected kind: the document starts with <\(root)>, not <\(expected)>.")
            }
        }
    }
}

/// A lot being read: values land on `lot` as fields arrive; the item and color are collected as raw text
/// and become the reference in `settled()`. Values that depend on another field (the total weight needs
/// the quantity, the stockroom comes in two parts) wait until then too.
struct LotDraft {
    var lot: BrickLink.Lot
    var raw: BrickLink.RawReference
    /// Whether a field named the item or color (a difference base that doesn't keeps the lot's reference).
    var namesReference = false
    var totalWeight: Double?
    var isStockroom: Bool?
    var stockroomID: BrickLink.Stockroom?

    init(lot: BrickLink.Lot = BrickLink.Lot(), raw: BrickLink.RawReference = BrickLink.RawReference()) {
        self.lot = lot
        self.raw = raw
    }

    /// Edits the raw item/color text.
    mutating func reference(_ edit: (inout BrickLink.RawReference) -> Void) {
        edit(&raw)
        namesReference = true
    }

    func settled() -> BrickLink.Lot {
        var lot = lot
        if namesReference || !lot.reference.isResolved { lot.reference = .unresolved(raw) }
        if let totalWeight { lot.totalWeight = totalWeight }
        switch (isStockroom, stockroomID) {
        case (false?, _): lot.stockroom = .none
        case let (_, id?): lot.stockroom = id
        case (true?, nil): lot.stockroom = .a
        case (nil, nil): break
        }
        return lot
    }
}

/// The text forms values take in the formats, and their (forgiving) parsers.
enum FieldText {
    static func amount(_ value: Double) -> String { String(format: "%.3f", finite(value)) }
    static func grams(_ value: Double) -> String { String(format: "%.4f", finite(value)) }
    static func yesNo(_ value: Bool) -> String { value ? "Y" : "N" }

    /// `nil` unless the whole text is a number; `allowsGrouping` drops thousands commas first (`1,752`).
    static func integer(_ text: String, allowsGrouping: Bool = false) -> Int? {
        let text = text.trimmingCharacters(in: .whitespaces)
        return Int(text) ?? (allowsGrouping ? Int(text.replacing(",", with: "")) : nil)
    }

    static func number(_ text: String, allowsGrouping: Bool = false) -> Double? {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard let value = Double(text) ?? (allowsGrouping ? Double(text.replacing(",", with: "")) : nil), value.isFinite else { return nil }
        return value
    }

    static func flag(_ text: String) -> Bool {
        switch text.trimmingCharacters(in: .whitespaces).uppercased() {
        case "N", "NO", "FALSE", "0": false
        default: true // `<Retain/>` is yes
        }
    }

    static func itemType(_ text: String) -> Character? {
        let text = text.trimmingCharacters(in: .whitespaces)
        return text.count == 1 ? text.first : nil
    }

    static func condition(_ value: BrickLink.Condition) -> String {
        switch value {
        case .new: "N"
        case .used: "U"
        case .any: "X"
        }
    }

    static func condition(_ text: String) -> BrickLink.Condition? {
        switch text.trimmingCharacters(in: .whitespaces).uppercased() {
        case "N": .new
        case "U": .used
        case "X": .any
        default: nil
        }
    }

    /// Sub-condition letters: `C`omplete, `I`ncomplete; sealed is `M` in `.bsx`, `S` in BrickLink XML.
    static func subCondition(_ value: BrickLink.SubCondition, sealed: String) -> String? {
        switch value {
        case .none: nil
        case .complete: "C"
        case .incomplete: "I"
        case .sealed: sealed
        }
    }

    static func subCondition(_ text: String) -> BrickLink.SubCondition {
        switch text.trimmingCharacters(in: .whitespaces).uppercased() {
        case "C": .complete
        case "I", "B": .incomplete
        case "M", "S": .sealed
        default: .none
        }
    }

    static func stockroom(_ value: BrickLink.Stockroom) -> String? {
        switch value {
        case .none: nil
        case .a: "A"
        case .b: "B"
        case .c: "C"
        }
    }

    static func stockroom(_ text: String) -> BrickLink.Stockroom? {
        switch text.trimmingCharacters(in: .whitespaces).uppercased() {
        case "A": .a
        case "B": .b
        case "C": .c
        default: nil
        }
    }

    // MARK: HTML entities

    /// BrickLink stores lot texts as HTML: `&`, `<` and `>` travel as entities inside the XML.
    static func htmlEscaped(_ text: String) -> String {
        text.replacing("&", with: "&amp;").replacing("<", with: "&lt;").replacing(">", with: "&gt;")
    }

    static func htmlUnescaped(_ text: String) -> String {
        guard text.contains("&") else { return text }
        return text.replacing("&lt;", with: "<").replacing("&gt;", with: ">").replacing("&quot;", with: "\"")
            .replacing("&amp;", with: "&")
    }

    // MARK: Dates

    /// UTC, whole seconds: `2024-03-09T16:02:03Z`.
    static func isoDate(_ date: Date) -> String {
        Date(timeIntervalSince1970: date.timeIntervalSince1970.rounded(.down)).formatted(.iso8601)
    }

    static func isoDate(_ text: String) -> Date? {
        let text = text.trimmingCharacters(in: .whitespaces)
        if text.isEmpty { return nil }
        if let date = try? Date(text, strategy: .iso8601) { return date }
        if let date = try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) { return date }
        return try? Date(text, strategy: Date.ISO8601FormatStyle().year().month().day())
    }
}
