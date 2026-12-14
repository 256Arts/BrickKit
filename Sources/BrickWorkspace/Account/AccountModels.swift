import Foundation

extension BrickLink {
    /// A calendar date with no time of day or time zone, as BrickLink reports order dates.
    public struct Day: Hashable, Comparable, Codable, Sendable, CustomStringConvertible {
        public var year: Int
        public var month: Int
        public var day: Int

        public init(year: Int, month: Int, day: Int) {
            self.year = year
            self.month = month
            self.day = day
        }

        /// The day `date` falls on in `timeZone`.
        public init(_ date: Date, in timeZone: TimeZone = .current) {
            let parts = Self.calendar(timeZone).dateComponents([.year, .month, .day], from: date)
            self.init(year: parts.year ?? 1970, month: parts.month ?? 1, day: parts.day ?? 1)
        }

        /// Parses `yyyy-MM-dd`; anything after the day (a time, a zone) is ignored.
        public init?(_ text: some StringProtocol) {
            let parts = text.prefix(10).split(separator: "-", omittingEmptySubsequences: false)
            guard parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
                  (1 ... 12).contains(month), (1 ... 31).contains(day) else { return nil }
            self.init(year: year, month: month, day: day)
        }

        /// The start of the day in `timeZone`.
        public func date(in timeZone: TimeZone = .current) -> Date {
            let calendar = Self.calendar(timeZone)
            let date = calendar.date(from: DateComponents(year: year, month: month, day: day)) ?? .distantPast
            return calendar.startOfDay(for: date)
        }

        /// The day `days` later (earlier when negative).
        public func adding(days: Int) -> Day {
            let utc = TimeZone(identifier: "UTC")!
            let calendar = Self.calendar(utc)
            return Day(calendar.date(byAdding: .day, value: days, to: date(in: utc)) ?? date(in: utc), in: utc)
        }

        public static func < (a: Day, b: Day) -> Bool {
            (a.year, a.month, a.day) < (b.year, b.month, b.day)
        }

        /// `yyyy-MM-dd`.
        public var description: String {
            func pad(_ value: Int, _ width: Int) -> String {
                let text = String(abs(value))
                return (value < 0 ? "-" : "") + String(repeating: "0", count: max(0, width - text.count)) + text
            }
            return "\(pad(year, 4))-\(pad(month, 2))-\(pad(day, 2))"
        }

        /// Encodes as `yyyy-MM-dd`.
        public func encode(to encoder: any Encoder) throws {
            var container = encoder.singleValueContainer()
            try container.encode(description)
        }

        public init(from decoder: any Decoder) throws {
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            guard let day = Day(text) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not a yyyy-MM-dd date: \(text)")
            }
            self = day
        }

        private static func calendar(_ timeZone: TimeZone) -> Calendar {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            return calendar
        }
    }

    /// Which orders to download.
    public enum OrderQuery: Hashable, Sendable {
        /// Orders placed between two days, both included.
        case dates(from: Day, to: Day)
        /// Orders placed in the last `n` days, today included.
        case lastDays(Int)
        /// One order by its id.
        case id(String)
    }

    /// A BrickLink order, received (as the seller) or placed (as the buyer). Property names follow BrickLink's
    /// order resource; money is in `currencyCode` unless noted.
    public struct Order: Identifiable, Hashable, Codable, Sendable {
        /// Whether the account sold or bought.
        public enum Kind: String, Hashable, Codable, Sendable, CaseIterable {
            case received, placed
        }

        /// BrickLink's order statuses.
        public enum Status: String, Hashable, Codable, Sendable, CaseIterable {
            case pending = "Pending"
            case updated = "Updated"
            case processing = "Processing"
            case ready = "Ready"
            case paid = "Paid"
            case packed = "Packed"
            case shipped = "Shipped"
            case received = "Received"
            case completed = "Completed"
            /// Order cancel request.
            case ocr = "OCR"
            /// Non-paying buyer.
            case npb = "NPB"
            /// Non-paying buyer, cancelled.
            case npx = "NPX"
            /// Non-responding seller.
            case nrs = "NRS"
            /// Non-shipping seller.
            case nss = "NSS"
            case cancelled = "Cancelled"
            /// A status this version doesn't know.
            case unknown = "Unknown"

            /// Reads a status as BrickLink spells it, in any case; unrecognised values are `.unknown`.
            public init(brickLink text: String) {
                let folded = text.trimmingCharacters(in: .whitespaces).lowercased()
                self = Self.allCases.first { $0.rawValue.lowercased() == folded } ?? .unknown
            }

            public init(from decoder: any Decoder) throws {
                self.init(brickLink: try decoder.singleValueContainer().decode(String.self))
            }

            public var localizedName: String {
                switch self {
                case .pending: String(localized: "Pending")
                case .updated: String(localized: "Updated")
                case .processing: String(localized: "Processing")
                case .ready: String(localized: "Ready")
                case .paid: String(localized: "Paid")
                case .packed: String(localized: "Packed")
                case .shipped: String(localized: "Shipped")
                case .received: String(localized: "Received")
                case .completed: String(localized: "Completed")
                case .ocr: String(localized: "Order Cancel Request (OCR)")
                case .npb: String(localized: "Non-Paying Buyer (NPB)")
                case .npx: String(localized: "Non-Paying Buyer Cancelled (NPX)")
                case .nrs: String(localized: "Non-Responding Seller (NRS)")
                case .nss: String(localized: "Non-Shipping Seller (NSS)")
                case .cancelled: String(localized: "Cancelled")
                case .unknown: String(localized: "Unknown")
                }
            }

            /// The statuses a seller can give a received order (`AccountService.setStatus`), in fulfillment order.
            /// BrickLink decides which changes it accepts from the current status.
            public static let sellerSettable: [Status] = [.pending, .updated, .processing, .ready, .paid, .packed, .shipped, .completed]

            /// Shipped or later: the buyer has (or is getting) the items.
            public var isShippedOrLater: Bool { self == .shipped || self == .received || self == .completed }
        }

        /// What a buyer and seller said about each other after an order.
        public struct Feedback: Hashable, Codable, Sendable {
            public enum Rating: Int, Hashable, Codable, Sendable, CaseIterable {
                case praise, neutral, complaint

                public var localizedName: String {
                    switch self {
                    case .praise: String(localized: "Praise")
                    case .neutral: String(localized: "Neutral")
                    case .complaint: String(localized: "Complaint")
                    }
                }
            }

            public var rating: Rating
            public var comment: String
            /// Left by the account's member (else by the other party, about the member).
            public var isMine: Bool
            public var date: Date?

            public init(rating: Rating, comment: String, isMine: Bool, date: Date? = nil) {
                self.rating = rating
                self.comment = comment
                self.isMine = isMine
                self.date = date
            }
        }

        public var id: String
        public var kind: Kind
        /// When the order was placed.
        public var date: Day
        /// When the status last changed.
        public var lastUpdated: Day?
        /// The buyer of a received order, the seller of a placed one.
        public var otherParty = ""
        public var status = Status.unknown

        /// Items before shipping and other charges.
        public var subtotal = 0.0
        /// Subtotal plus shipping, insurance and additional charges, less credits.
        public var grandTotal = 0.0
        public var shipping = 0.0
        public var insurance = 0.0
        /// The seller's first additional charge (`etc1`).
        public var additionalCharge1 = 0.0
        /// The seller's second additional charge (`etc2`).
        public var additionalCharge2 = 0.0
        public var credit = 0.0
        /// Coupon credit.
        public var coupon = 0.0
        /// Sales tax collected by BrickLink.
        public var salesTax = 0.0
        public var vatCollectedByBrickLink = 0.0
        public var vatChargedBySeller = 0.0
        /// What the buyer pays, taxes included.
        public var finalTotal = 0.0
        /// ISO 4217 code of the order's prices (the seller's currency).
        public var currencyCode = "USD"
        /// ISO 4217 code the buyer pays in (`disp_cost`).
        public var paymentCurrencyCode = "USD"

        /// Distinct lots.
        public var lotCount = 0
        /// Items across all lots.
        public var itemCount = 0

        public var paymentMethod = ""
        public var paymentStatus = ""
        public var paymentDate: Day?

        public var remarks = ""
        public var trackingNumbers = ""
        /// ISO 3166-1 alpha-2 code of the other party's country.
        public var countryCode = ""
        /// The shipping address; `nil` until it's fetched.
        public var address: String?
        /// The buyer's phone number; `nil` until it's fetched.
        public var phone: String?

        /// Opaque data an account service stores to rebuild the order's lots without downloading them again.
        public var payload = Data()

        public init(id: String, kind: Kind, date: Day) {
            self.id = id
            self.kind = kind
            self.date = date
        }

        /// "Order #1234 (buyer)".
        public var title: String {
            String(localized: "Order #\(id) (\(otherParty))")
        }
    }

    /// The account's shopping cart in one store.
    public struct Cart: Identifiable, Hashable, Codable, Sendable {
        public var sellerID: Int
        public var sellerName = ""
        public var storeName = ""
        /// The store is in the buyer's country (BrickLink splits carts into domestic and international).
        public var isDomestic = false
        public var lastUpdated: Day?
        public var total = 0.0
        public var currencyCode = "USD"
        public var lotCount = 0
        public var itemCount = 0
        /// ISO 3166-1 alpha-2 code of the store's country.
        public var countryCode = ""

        public var id: Int { sellerID }

        public init(sellerID: Int) {
            self.sellerID = sellerID
        }

        /// "Cart in Store Name".
        public var title: String {
            String(localized: "Cart in \(storeName)")
        }
    }

    /// One of the account's wanted lists.
    public struct WantedList: Identifiable, Hashable, Codable, Sendable {
        public var id: Int
        public var name = ""
        public var description = ""
        /// How much of the list is filled, 0...1.
        public var filled = 0.0
        public var lotCount = 0
        public var itemCount = 0
        /// Items still wanted.
        public var itemLeftCount = 0

        public init(id: Int) {
            self.id = id
        }

        /// "Wanted List Name", or the id for an unnamed list.
        public var title: String {
            String(localized: "Wanted List \(name.isEmpty ? String(id) : name)")
        }
    }
}
