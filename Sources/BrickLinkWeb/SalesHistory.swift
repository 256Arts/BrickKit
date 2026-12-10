import BrickCore
import Foundation

/// One month of BrickLink sales of an item in one condition, in USD (like price guides).
public struct MonthlySales: Codable, Hashable, Sendable {
    /// The first of the month.
    public var month: Date
    /// "Times Sold".
    public var lots: Int
    public var quantity: Int
    /// The month's quantity-weighted average price.
    public var quantityAverage: Double
    /// The month's plain average price (each sale counts once); nil in histories cached before it was read.
    public var average: Double?

    public init(month: Date, lots: Int, quantity: Int, quantityAverage: Double, average: Double? = nil) {
        self.month = month
        self.lots = lots
        self.quantity = quantity
        self.quantityAverage = quantityAverage
        self.average = average
    }
}

/// The monthly sales on BrickLink's price guide page (catalogPG.asp), which the affiliate API's six-month totals
/// don't break down. Newest month first, as the page lists them; older months are the odd straggler sale.
public struct SalesHistory: Codable, Hashable, Sendable {
    public var new: [MonthlySales] = []
    public var used: [MonthlySales] = []
    public var fetched: Date

    public init(new: [MonthlySales] = [], used: [MonthlySales] = [], fetched: Date) {
        self.new = new
        self.used = used
        self.fetched = fetched
    }

    public subscript(condition: BrickLink.Condition) -> [MonthlySales] {
        condition == .new ? new : used
    }

    public var isEmpty: Bool { new.isEmpty && used.isEmpty }
}

// MARK: - Parsing

extension SalesHistory {
    public enum ParseError: LocalizedError, Equatable {
        case unknownCurrency(String)

        public var errorDescription: String? {
            switch self {
            case let .unknownCurrency(label): String(localized: "BrickLink shows prices in an unknown currency (\(label)).")
            }
        }
    }

    /// Reads the page's sales columns as `innerText` (sold new, sold used, then the two for-sale columns, which are
    /// ignored). Prices are in the visitor's currency; `usdRate` gives units of a currency code per US dollar.
    public static func parse(columns: [String], fetched: Date, usdRate: (String) -> Double?, calendar: Calendar = .current) throws -> SalesHistory {
        var history = SalesHistory(fetched: fetched)
        if columns.count > 0 { history.new = try parseColumn(columns[0], usdRate: usdRate, calendar: calendar) }
        if columns.count > 1 { history.used = try parseColumn(columns[1], usdRate: usdRate, calendar: calendar) }
        return history
    }

    /// A month header ("December 2026"), then each sale, then the month's summary ("Times Sold:", "Total Qty:",
    /// "Qty Avg Price:"…), one per line with tab-separated cells.
    static func parseColumn(_ text: String, usdRate: (String) -> Double?, calendar: Calendar) throws -> [MonthlySales] {
        var months: [MonthlySales] = []
        var month: Date?
        var lots = 0, quantity = 0
        var average: Double?
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MMMM yyyy"
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone

        for rawLine in text.components(separatedBy: .newlines) {
            let line = rawLine.replacingOccurrences(of: "\u{a0}", with: " ").trimmingCharacters(in: .whitespaces)
            if let date = formatter.date(from: line) {
                month = date
                lots = 0
                quantity = 0
                average = nil
                continue
            }
            let cells = line.components(separatedBy: "\t").map { $0.trimmingCharacters(in: .whitespaces) }
            guard cells.count >= 2, let label = cells.first, let value = cells.last else { continue }
            switch label {
            case "Times Sold:":
                lots = Int(value.filter(\.isNumber)) ?? 0
            case "Total Qty:":
                quantity = Int(value.filter(\.isNumber)) ?? 0
            case "Avg Price:":
                if let (code, amount) = try? price(value), let rate = usdRate(code), rate > 0 { average = amount / rate }
            case "Qty Avg Price:":
                guard let start = month else { continue }
                let (code, amount) = try price(value)
                guard let rate = usdRate(code), rate > 0 else { throw ParseError.unknownCurrency(code) }
                months.append(MonthlySales(month: start, lots: lots, quantity: quantity, quantityAverage: amount / rate, average: average))
                month = nil
            default:
                break
            }
        }
        return months
    }

    /// "CA $1,105.0912", "~US $0.12", "EUR 0.5000" → (ISO code, amount).
    public static func price(_ text: String) throws -> (code: String, amount: Double) {
        let text = text.replacingOccurrences(of: "~", with: "").trimmingCharacters(in: .whitespaces)
        guard let digit = text.firstIndex(where: \.isNumber) else { throw ParseError.unknownCurrency(text) }
        let label = text[..<digit].trimmingCharacters(in: .whitespaces)
        let amount = Double(text[digit...].filter { $0.isNumber || $0 == "." }) ?? 0
        return (try currencyCode(label), amount)
    }

    /// BrickLink writes dollars as country + "$" ("US $", "CA $") and most others as ISO codes.
    static func currencyCode(_ label: String) throws -> String {
        switch label {
        case "$": return "USD"
        case "€": return "EUR"
        case "£": return "GBP"
        case "¥": return "JPY"
        case "NT $": return "TWD"
        default: break
        }
        let parts = label.split(separator: " ")
        if parts.count == 2, parts[1] == "$", parts[0].count == 2, parts[0].allSatisfy(\.isUppercase) {
            return parts[0] + "D"
        }
        if label.count == 3, label.allSatisfy(\.isUppercase) { return label }
        throw ParseError.unknownCurrency(label)
    }
}
