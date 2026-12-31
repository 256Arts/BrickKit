import BrickCore
import Foundation

// Replies of the Store API (snake_case keys, decoded with `.convertFromSnakeCase`). Prices arrive as strings.

/// A price as BrickLink sends it ("1.2345"); also accepts plain numbers.
public struct APIDecimal: Decodable, Hashable, Sendable {
    public var value: Double

    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) { value = Double(s) ?? 0 } else { value = try c.decode(Double.self) }
    }
}

public struct ItemReference: Decodable, Hashable, Sendable {
    public var no: String
    public var name: String?
    public var type: String
    public var categoryId: Int?

    /// The item type code (`P`, `S`, …).
    public var typeID: Character? { BrickLink.itemTypeID(apiItemType: type) }
}

public struct CatalogItemInfo: Decodable, Hashable, Sendable {
    public var no: String
    public var name: String
    public var type: String
    public var categoryId: Int?
    public var imageUrl: String?
    public var thumbnailUrl: String?
    public var weight: APIDecimal?
    public var yearReleased: Int?
    public var isObsolete: Bool?

    public var imageURL: URL? { resolveProtocolRelative(imageUrl) }
    public var thumbnailURL: URL? { resolveProtocolRelative(thumbnailUrl) }
}

public struct ItemImage: Decodable, Hashable, Sendable {
    public var type: String
    public var no: String
    public var colorId: Int
    public var thumbnailUrl: String

    public var thumbnailURL: URL? { resolveProtocolRelative(thumbnailUrl) }
}

public struct SubsetEntry: Decodable, Hashable, Sendable {
    public struct Entry: Decodable, Hashable, Sendable {
        public var item: ItemReference
        public var colorId: Int
        public var quantity: Int
        public var extraQuantity: Int
        public var isAlternate: Bool
        public var isCounterpart: Bool
    }

    public var matchNo: Int
    public var entries: [Entry]
}

public enum PriceGuideType: String, Sendable {
    /// The last six months of sales.
    case sold
    /// Lots currently for sale.
    case stock
}

public struct PriceGuideReply: Decodable, Hashable, Sendable {
    public var item: ItemReference
    public var newOrUsed: String
    public var currencyCode: String
    public var minPrice: APIDecimal
    public var maxPrice: APIDecimal
    /// Average price per lot.
    public var avgPrice: APIDecimal
    /// Average price per item.
    public var qtyAvgPrice: APIDecimal
    /// Number of lots (sales or listings). Note: the reverse of the affiliate API's naming.
    public var unitQuantity: Int
    /// Number of items over all lots.
    public var totalQuantity: Int

    public var stats: BrickLink.PriceGuide.Stats {
        .init(lots: unitQuantity, quantity: totalQuantity, lowest: minPrice.value, average: avgPrice.value,
              quantityAverage: qtyAvgPrice.value, highest: maxPrice.value)
    }
}

public struct ColorInfo: Decodable, Hashable, Sendable {
    public var colorId: Int
    public var colorName: String
    public var colorCode: String
    public var colorType: String
}

public struct CategoryInfo: Decodable, Hashable, Sendable {
    public var categoryId: Int
    public var categoryName: String
    public var parentId: Int
}

public struct StoreInventoryItem: Decodable, Hashable, Sendable {
    public var inventoryId: Int
    public var item: ItemReference
    public var colorId: Int
    public var colorName: String?
    public var quantity: Int
    /// N or U.
    public var newOrUsed: String
    /// C (complete), B (incomplete), S (sealed); sets only.
    public var completeness: String?
    public var unitPrice: APIDecimal
    public var bindId: Int?
    public var description: String?
    public var remarks: String?
    public var bulk: Int?
    public var isRetain: Bool?
    public var isStockRoom: Bool?
    public var stockRoomId: String?
    public var dateCreated: Date?
    public var myCost: APIDecimal?
    public var saleRate: Int?
    public var tierQuantity1: Int?
    public var tierPrice1: APIDecimal?
    public var tierQuantity2: Int?
    public var tierPrice2: APIDecimal?
    public var tierQuantity3: Int?
    public var tierPrice3: APIDecimal?
    public var myWeight: APIDecimal?

    public var condition: BrickLink.Condition { newOrUsed == "N" ? .new : .used }
}

public enum OrderDirection: String, Sendable {
    /// Orders received (the member is the seller).
    case incoming = "in"
    /// Orders placed (the member is the buyer).
    case outgoing = "out"
}

public struct OrderSummary: Decodable, Hashable, Sendable {
    public struct Payment: Decodable, Hashable, Sendable {
        public var method: String?
        public var currencyCode: String?
        public var datePaid: Date?
        public var status: String?
    }

    public struct Cost: Decodable, Hashable, Sendable {
        public var currencyCode: String?
        public var subtotal: APIDecimal?
        /// Inclusive of tax, shipping and other costs (and of sales tax collected by BrickLink).
        public var grandTotal: APIDecimal?
        /// `grand_total` less the sales tax collected by BrickLink (order details only).
        public var finalTotal: APIDecimal?
        /// `salesTax_collected_by_BL` (order details only; spelled as `.convertFromSnakeCase` reads it).
        public var salestaxCollectedByBl: APIDecimal?
        public var etc1: APIDecimal?
        public var etc2: APIDecimal?
        public var shipping: APIDecimal?
        public var insurance: APIDecimal?
        public var credit: APIDecimal?
        public var coupon: APIDecimal?
        public var salesTax: APIDecimal?
        public var vatRate: APIDecimal?
        public var vatAmount: APIDecimal?
    }

    /// The `shipping` block of an order's details.
    public struct Shipping: Decodable, Hashable, Sendable {
        public struct Address: Decodable, Hashable, Sendable {
            public struct Name: Decodable, Hashable, Sendable {
                public var full: String?
                public var first: String?
                public var last: String?
            }

            public var name: Name?
            /// The whole address as the buyer typed it (not well formatted).
            public var full: String?
            public var address1: String?
            public var address2: String?
            /// ISO 3166-1 alpha-2, except `UK` for the United Kingdom.
            public var countryCode: String?
            public var city: String?
            public var state: String?
            public var postalCode: String?
            public var phoneNumber: String?
        }

        public var method: String?
        public var trackingNo: String?
        public var trackingLink: String?
        public var dateShipped: Date?
        public var address: Address?
    }

    public var orderId: Int
    public var dateOrdered: Date
    public var dateStatusChanged: Date?
    public var sellerName: String
    public var storeName: String?
    public var buyerName: String
    public var buyerEmail: String?
    public var buyerOrderCount: Int?
    public var requireInsurance: Bool?
    public var status: String
    public var isInvoiced: Bool?
    public var isFiled: Bool?
    /// `salesTax_collected_by_bl`: whether BrickLink collects sales tax (order details only; spelled as
    /// `.convertFromSnakeCase` reads it).
    public var salestaxCollectedByBl: Bool?
    public var remarks: String?
    public var totalCount: Int
    public var uniqueCount: Int
    public var totalWeight: APIDecimal?
    public var payment: Payment?
    /// Order details only.
    public var shipping: Shipping?
    public var cost: Cost?
    /// `cost` in the buyer's display currency.
    public var dispCost: Cost?
}

public struct OrderItem: Decodable, Hashable, Sendable {
    public var inventoryId: Int?
    public var item: ItemReference
    public var colorId: Int
    public var colorName: String?
    public var quantity: Int
    public var newOrUsed: String
    public var completeness: String?
    public var unitPrice: APIDecimal
    public var unitPriceFinal: APIDecimal?
    public var currencyCode: String?
    public var remarks: String?
    public var description: String?
    public var weight: APIDecimal?

    public var condition: BrickLink.Condition { newOrUsed == "N" ? .new : .used }
}

/// BrickLink returns protocol-relative URLs (`//img.bricklink.com/...`).
func resolveProtocolRelative(_ string: String?) -> URL? {
    guard let string, !string.isEmpty else { return nil }
    return URL(string: string.hasPrefix("//") ? "https:\(string)" : string)
}

/// Feedback rating (`POST /feedback`).
public enum FeedbackRating: Int, Decodable, Sendable {
    case praise = 0
    case neutral = 1
    case complaint = 2
}

/// Feedback left on an order (`GET /orders/{id}/feedback`).
public struct Feedback: Decodable, Hashable, Sendable {
    public var feedbackId: Int?
    public var orderId: Int?
    /// The member who left it.
    public var from: String?
    /// The member it's about.
    public var to: String?
    public var dateRated: Date?
    public var rating: FeedbackRating
    /// "S" = a rating of the seller (left by the buyer), "B" = a rating of the buyer (left by the seller).
    public var ratingOfBs: String?
    public var comment: String?
    public var reply: String?
}
