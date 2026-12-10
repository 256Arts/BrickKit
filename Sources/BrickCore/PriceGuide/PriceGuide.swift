import Foundation

extension BrickLink {
    /// Which VAT BrickLink folds into price guide prices (`vat_type` of the affiliate API).
    public enum VatType: Int, CaseIterable, Codable, Hashable, Sendable {
        case excluded = 0
        case eu = 1
        case norway = 2
        case uk = 3
    }

    /// BrickLink sales statistics for one item and color: the last six months of sales and the lots
    /// currently for sale, each for new and used. All prices are in USD.
    public struct PriceGuide: Hashable, Sendable {
        public enum Time: String, CaseIterable, Codable, Hashable, Sendable {
            /// Sold during the last six months.
            case recentSales
            /// Currently for sale.
            case current
        }

        public enum PriceType: String, CaseIterable, Codable, Hashable, Sendable {
            case lowest, average, quantityAverage, highest
        }

        public struct Key: Hashable, Sendable, CustomStringConvertible {
            public var itemTypeID: Character
            public var itemID: String
            public var colorID: UInt32
            public var vatType: VatType

            public init(itemTypeID: Character, itemID: String, colorID: UInt32, vatType: VatType = .excluded) {
                self.itemTypeID = itemTypeID
                self.itemID = itemID
                self.colorID = colorID
                self.vatType = vatType
            }

            /// Item types without colors use color 0 ("not applicable").
            public init?(item: Item, color: Color?, vatType: VatType = .excluded) {
                guard let typeID = item.itemTypeID else { return nil }
                let colorID = color?.id ?? 0
                self.init(itemTypeID: typeID, itemID: item.id, colorID: colorID == Color.invalidID ? 0 : colorID, vatType: vatType)
            }

            /// Disk cache id: `P/3001/5/<vat>`.
            public var cacheID: String { "\(itemTypeID)/\(itemID)/\(colorID)/\(vatType.rawValue)" }

            public var description: String { cacheID }
        }

        /// One cell of the price guide.
        public struct Stats: Hashable, Sendable, Codable {
            /// Number of lots (sales or listings).
            public var lots: Int
            /// Number of items over all lots.
            public var quantity: Int
            public var lowest: Double
            /// Average price per lot.
            public var average: Double
            /// Average price per item (quantity weighted).
            public var quantityAverage: Double
            public var highest: Double

            public init(lots: Int = 0, quantity: Int = 0, lowest: Double = 0, average: Double = 0,
                        quantityAverage: Double = 0, highest: Double = 0) {
                self.lots = lots
                self.quantity = quantity
                self.lowest = lowest
                self.average = average
                self.quantityAverage = quantityAverage
                self.highest = highest
            }

            public subscript(price: PriceType) -> Double {
                switch price {
                case .lowest: lowest
                case .average: average
                case .quantityAverage: quantityAverage
                case .highest: highest
                }
            }

            public var isEmpty: Bool { lots == 0 && quantity == 0 }

            enum CodingKeys: String, CodingKey { case lots = "l", quantity = "q", lowest = "min", average = "avg", quantityAverage = "qavg", highest = "max" }
        }

        public struct Data: Hashable, Sendable, Codable {
            public var recentSalesNew = Stats(), recentSalesUsed = Stats(), currentNew = Stats(), currentUsed = Stats()

            public init() {}

            public subscript(time: Time, condition: Condition) -> Stats {
                get {
                    switch (time, condition) {
                    case (.recentSales, .new): recentSalesNew
                    case (.recentSales, .used), (.recentSales, .any): recentSalesUsed
                    case (.current, .new): currentNew
                    case (.current, .used), (.current, .any): currentUsed
                    }
                }
                set {
                    switch (time, condition) {
                    case (.recentSales, .new): recentSalesNew = newValue
                    case (.recentSales, .used), (.recentSales, .any): recentSalesUsed = newValue
                    case (.current, .new): currentNew = newValue
                    case (.current, .used), (.current, .any): currentUsed = newValue
                    }
                }
            }

            /// Nobody sold or listed this item and color.
            public var isEmpty: Bool { recentSalesNew.isEmpty && recentSalesUsed.isEmpty && currentNew.isEmpty && currentUsed.isEmpty }
        }

        public let key: Key
        public let data: Data
        /// When this price guide was fetched.
        public let lastUpdated: Date

        public init(key: Key, data: Data, lastUpdated: Date) {
            self.key = key
            self.data = data
            self.lastUpdated = lastUpdated
        }

        public subscript(time: Time, condition: Condition) -> Stats { data[time, condition] }

        public func price(_ time: Time, _ condition: Condition, _ price: PriceType) -> Double {
            data[time, condition][price]
        }
    }
}
