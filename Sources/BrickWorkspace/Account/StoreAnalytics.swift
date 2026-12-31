import Foundation

extension BrickLink {
    /// Seller performance by order date. Only orders marked paid, packed or shipped or later count;
    /// the amount is the merchandise subtotal, not the buyer's payment or the seller's profit.
    public struct StoreAnalytics: Sendable {
        public enum Period: Int, CaseIterable, Sendable {
            case week = 7, month = 30, quarter = 90

            public func dates(ending today: Day) -> ClosedRange<Day> {
                today.adding(days: 1 - rawValue)...today
            }
        }

        public struct DailySales: Identifiable, Sendable {
            public let id: Day
            public let subtotal: Double
            public let orderCount: Int
        }

        /// Seller currencies are never added together, even when the buyer paid in the same currency.
        public struct Sales: Identifiable, Sendable {
            public let currencyCode: String
            public let days: [DailySales]
            public let subtotal: Double
            public let orderCount: Int
            public var id: String { currencyCode }
            public var averageOrder: Double { subtotal / Double(orderCount) }
        }

        public let dates: ClosedRange<Day>
        public let orderCount: Int
        public let itemCount: Int
        public let lotCount: Int
        public let buyerCount: Int
        /// Named buyers with more than one sale within this period, regardless of currency.
        public let repeatBuyerCount: Int
        /// Included in order and buyer counts but not monetary figures.
        public let missingCurrencyCount: Int
        public let sales: [Sales]

        /// `orders` is the account's merged cache (one entry per order ID).
        public init(orders: [Order], period: Period, ending today: Day) {
            let dates = period.dates(ending: today)
            self.dates = dates
            let sold = orders.filter {
                $0.kind == .received && dates.contains($0.date)
                    && ($0.status == .paid || $0.status == .packed || $0.status.isShippedOrLater)
            }
            orderCount = sold.count
            itemCount = sold.reduce(0) { $0 + $1.itemCount }
            lotCount = sold.reduce(0) { $0 + $1.lotCount }
            let buyers = Dictionary(grouping: sold) { $0.otherParty.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
                .filter { !$0.key.isEmpty }
            buyerCount = buyers.count
            repeatBuyerCount = buyers.values.count { $0.count > 1 }

            var byCurrency = Dictionary(grouping: sold) { $0.currencyCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
            missingCurrencyCount = byCurrency.removeValue(forKey: "")?.count ?? 0
            let days = (0..<period.rawValue).map { dates.lowerBound.adding(days: $0) }
            sales = byCurrency.map { code, orders in
                let byDay = Dictionary(grouping: orders, by: \.date)
                let daily = days.map { day in
                    let orders = byDay[day] ?? []
                    return DailySales(id: day, subtotal: orders.reduce(0) { $0 + $1.subtotal }, orderCount: orders.count)
                }
                return Sales(currencyCode: code, days: daily, subtotal: daily.reduce(0) { $0 + $1.subtotal }, orderCount: orders.count)
            }.sorted { $0.currencyCode < $1.currencyCode }
        }
    }
}
