import BrickCore
import Foundation

extension BrickLink {
    /// A change to a number field, applied to each lot's own value. One operation type serves every number
    /// column (prices, costs, quantities, tiers, weight), so the app, App Intents and MCP share one edit.
    public enum NumericOperation: Hashable, Sendable, Codable {
        /// Every lot gets `value`.
        case set(to: Double)
        /// Adds `amount` (negative to subtract).
        case add(amount: Double)
        /// Multiplies by `factor`.
        case scale(by: Double)
        /// Changes by a percentage: `+10` raises by a tenth, `-25` takes a quarter off.
        case percent(by: Double)
        /// Divides by a whole number; for whole-number fields every lot must divide evenly or nothing changes.
        case divideExactly(by: Int)
        /// Rounds money with a pricing rounding (in the inventory's currency).
        case round(to: PricingStrategy.Rounding)
        /// Another field of the same lot, changed by `percent` (e.g. a tier price 10% below the price: `-10`).
        case relative(to: LotField, percent: Double)

        /// Whether the result depends on the lot's current value (so unused tiers are left alone).
        var isRelativeToCurrentValue: Bool {
            switch self {
            case .set, .relative: false
            case .add, .scale, .percent, .divideExactly, .round: true
            }
        }

        /// Throws when the operation can't apply to `field` at all, whatever the lots hold.
        func validate(for field: LotField) throws {
            func invalid() -> InventoryEditError { .invalidOperation(self, field) }
            switch self {
            case let .set(v), let .add(v), let .scale(v), let .percent(v):
                guard v.isFinite else { throw invalid() }
            case let .divideExactly(divisor):
                guard divisor > 0 else { throw invalid() }
            case .round:
                guard field.kind == .currency else { throw invalid() }
            case let .relative(other, percent):
                guard percent.isFinite, other != field, [.integer, .currency, .weight].contains(other.kind) else { throw invalid() }
            }
        }

        enum Outcome { case value(Double), skip, indivisible(by: Int) }

        /// The new value for a lot whose `field` holds `current`.
        func outcome(_ current: Double, field: LotField, row: Inventory.Row, currencyCode: String) -> Outcome {
            switch self {
            case let .set(value): return .value(value)
            case let .add(amount): return .value(current + amount)
            case let .scale(factor): return .value(current * factor)
            case let .percent(percent): return .value(current * (1 + percent / 100))
            case let .divideExactly(divisor):
                if field.numberLimits?.isWhole == true {
                    let whole = Int(current)
                    return whole % divisor == 0 ? .value(Double(whole / divisor)) : .indivisible(by: divisor)
                }
                return .value(current / Double(divisor))
            case let .round(rounding): return .value(rounding.round(current, currencyCode: currencyCode))
            case let .relative(other, percent):
                guard let source = other.number(row) else { return .skip }
                return .value(source * (1 + percent / 100))
            }
        }
    }

    /// A change to a free-text field.
    public enum TextOperation: Hashable, Sendable, Codable {
        case set(to: String)
        /// Appends each comma-separated tag that isn't there yet (`Lot.mergeTags`).
        case add(tags: String)
        /// Removes whole-word occurrences of a tag (`Lot.removeTag`).
        case remove(tag: String)

        public func applied(to text: String) -> String {
            switch self {
            case let .set(new): new
            case let .add(tags): Lot.mergeTags(tags, into: text) ?? text
            case let .remove(tag): Lot.removeTag(tag, from: text)
            }
        }
    }
}

// MARK: - Field limits

extension BrickLink.Lot {
    /// The largest item count BrickLink accepts for a lot.
    public static let maxQuantity = 9_999_999
}

extension BrickLink.LotField {
    /// The values a number field accepts.
    public struct NumberLimits: Hashable, Sendable {
        public var range: ClosedRange<Double>
        /// Results are rounded to whole numbers (counts, percentages).
        public var isWhole: Bool

        public func accepts(_ value: Double) -> Bool { value.isFinite && range.contains(value) }
    }

    /// What a number edit may set this field to; `nil` for fields that aren't edited as numbers.
    /// Change fields (`quantityDiff`, `priceDiff`) are checked through the field they change.
    public var numberLimits: NumberLimits? {
        let most = Double(BrickLink.Lot.maxQuantity), money = 0 ... Double.greatestFiniteMagnitude
        return switch self {
        case .quantity: .init(range: -most ... most, isWhole: true)
        case .quantityDiff: .init(range: -2 * most ... 2 * most, isWhole: true)
        case .have, .tierQ1, .tierQ2, .tierQ3: .init(range: 0 ... most, isWhole: true)
        case .bulk: .init(range: 1 ... most, isWhole: true)
        case .sale: .init(range: 0 ... 99, isWhole: true)
        case .price, .cost, .tierP1, .tierP2, .tierP3, .weight, .totalWeight: .init(range: money, isWhole: false)
        case .priceDiff: .init(range: -Double.greatestFiniteMagnitude ... Double.greatestFiniteMagnitude, isWhole: false)
        default: nil
        }
    }

    /// The tier a tier price belongs to: an operation on the lot's own value leaves unused tiers alone.
    var tierQuantityField: Self? {
        switch self {
        case .tierP1: .tierQ1
        case .tierP2: .tierQ2
        case .tierP3: .tierQ3
        default: nil
        }
    }

    /// Whether `value` (already rounded) is allowed for a lot with difference base `base`.
    func allows(_ value: Double, base: BrickLink.Lot?) -> Bool {
        guard let limits = numberLimits, limits.accepts(value) else { return false }
        switch self {
        case .quantityDiff: return base.map { Self.quantity.allows(Double($0.quantity) + value, base: nil) } ?? false
        case .priceDiff: return base.map { Self.price.allows($0.price + value, base: nil) } ?? false
        default: return true
        }
    }
}

// MARK: - Typed entries

extension BrickLink.NumericOperation {
    /// Parses what was typed into a number cell: a plain number sets the value; a leading sign or operator
    /// changes each lot's own value — "+10%", "-0.05", "×2", "/2". "=-5" sets a negative value.
    /// `nil` when the text isn't one of these (also "/0" and a percentage without a sign).
    public init?(entry text: String, locale: Locale = .current) {
        var text = text.trimmingCharacters(in: .whitespaces)
        guard let first = text.first else { return nil }
        let symbol: Character? = "+-−–×xX*/÷=".contains(first) ? first : nil
        if symbol != nil { text.removeFirst() }
        let isPercent = text.hasSuffix("%")
        if isPercent { text.removeLast() }
        text = text.trimmingCharacters(in: .whitespaces)
        var sign = 1.0
        if symbol == "=", let lead = text.first, "-−–".contains(lead) {
            sign = -1
            text.removeFirst()
        }
        guard !text.isEmpty, !"+-".contains(text.first!),
              let magnitude = (try? Double(text, format: .number.locale(locale))) ?? Double(text), magnitude.isFinite
        else { return nil }
        let number = sign * magnitude
        switch symbol {
        case "+": self = isPercent ? .percent(by: number) : .add(amount: number)
        case "-", "−", "–": self = isPercent ? .percent(by: -number) : .add(amount: -number)
        case _ where isPercent: return nil
        case "×", "x", "X", "*": self = .scale(by: number)
        case "/", "÷":
            guard number != 0 else { return nil }
            if number >= 1, number == number.rounded(), number <= Double(BrickLink.Lot.maxQuantity) {
                self = .divideExactly(by: Int(number))
            } else {
                self = .scale(by: 1 / number)
            }
        default: self = .set(to: number)
        }
    }
}
