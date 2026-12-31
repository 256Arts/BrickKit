import Foundation

extension BrickLink {
    /// A built-in demo account that never goes online, for App Review and App Store screenshots: a small
    /// LEGO store, received orders in every fulfillment state, placed orders, carts and wanted lists.
    /// Sign in with "demo" (in any field of the form); the credential is `"demo"`.
    ///
    /// Orders are dated relative to `today` so they always look recent. Lots refer to real BrickLink item and
    /// color ids, resolved with the catalog passed in (unresolved, with names, without one).
    public actor DemoAccountService: AccountService {
        public static let credential = "demo"

        private let fixedToday: Day?
        private var credential: String?
        /// Status changes and feedback made in this session (the demo data itself is rebuilt from `today`).
        private var statuses: [String: (status: Order.Status, day: Day)] = [:]
        private var leftFeedback: [String: Order.Feedback] = [:]

        /// - Parameter today: The day orders are dated from; `nil` = the current day.
        public init(today: Day? = nil) {
            fixedToday = today
        }

        public nonisolated var features: AccountFeatures {
            [.storeInventory, .receivedOrders, .placedOrders, .orderContacts, .carts, .wantedLists, .orderStatus, .feedback]
        }

        public nonisolated var signInForm: SignInForm {
            .init(fields: [.init(id: "demo", title: String(localized: "Demo"), isSecret: false)],
                  instructions: String(localized: "Enter “demo” to try a sample BrickLink store."),
                  helpTitle: String(localized: "BrickLink"),
                  helpURL: URL(string: "https://www.bricklink.com")!)
        }

        /// `"demo"` when any field says demo.
        public nonisolated func credential(from values: [String: String]) throws -> String {
            guard values.values.contains(where: Self.isDemoValue) else { throw AccountError.malformedCredentials }
            return Self.credential
        }

        public nonisolated func isDemo(_ credential: String?) -> Bool {
            credential.map(Self.isDemoValue) ?? false
        }

        private static func isDemoValue(_ value: String) -> Bool {
            value.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(credential) == .orderedSame
        }

        public func setCredential(_ credential: String?) { self.credential = credential }

        public func authenticate() throws {
            guard let credential else { throw AccountError.notSignedIn }
            guard isDemo(credential) else { throw AccountError.authenticationFailed(String(localized: "Not the demo account.")) }
        }

        public var isAuthenticated: Bool { isDemo(credential) }

        private var data: DemoData { DemoData(today: fixedToday ?? Day(.now)) }

        // MARK: Store and orders

        public func storeInventory(catalog: Catalog?) async throws -> XMLImport {
            try authenticate()
            let (lots, report) = DemoData.lots(DemoData.store, catalog: catalog, withLotIDs: true)
            return XMLImport(lots: lots, currencyCode: DemoData.currencyCode, report: report, purpose: .store)
        }

        public func orders(_ query: OrderQuery, catalog: Catalog?) async throws -> [Order] {
            try authenticate()
            let orders = data.orders.map { demo in
                var order = demo.order
                if let change = statuses[order.id] { (order.status, order.lastUpdated) = (change.status, change.day) }
                return order
            }
            switch query {
            case let .id(id):
                return orders.filter { $0.id == id }
            case let .dates(from, to):
                return orders.filter { from <= $0.date && $0.date <= to }
            case let .lastDays(days):
                let today = fixedToday ?? Day(.now)
                let from = today.adding(days: -max(days - 1, 0))
                return orders.filter { from <= $0.date && $0.date <= today }
            }
        }

        public func inventory(for order: Order, catalog: Catalog?) async throws -> (inventory: Inventory, report: ParseReport) {
            try authenticate()
            guard let demo = data.orders.first(where: { $0.order.id == order.id }) else { throw AccountError.notFound(order.title) }
            let (lots, report) = DemoData.lots(demo.lots, catalog: catalog, withLotIDs: demo.order.kind == .received)
            var inventory = Inventory(lots: lots, currencyCode: demo.order.currencyCode)
            inventory.orderID = order.id
            return (inventory, report)
        }

        public func contact(for order: Order) async throws -> (address: String, phone: String)? {
            try authenticate()
            guard let demo = data.orders.first(where: { $0.order.id == order.id }) else { throw AccountError.notFound(order.title) }
            return demo.order.address.map { ($0, demo.order.phone ?? "") }
        }

        // MARK: Order status and feedback

        public func setStatus(_ status: Order.Status, of order: Order) async throws -> Order {
            try authenticate()
            guard order.kind == .received, data.orders.contains(where: { $0.order.id == order.id }) else {
                throw AccountError.notFound(order.title)
            }
            let today = fixedToday ?? Day(.now)
            statuses[order.id] = (status, today)
            var updated = order
            updated.status = status
            updated.lastUpdated = today
            return updated
        }

        public func feedback(for order: Order) async throws -> [Order.Feedback] {
            try authenticate()
            guard let demo = data.orders.first(where: { $0.order.id == order.id }) else { throw AccountError.notFound(order.title) }
            var feedback = demo.feedback
            if let mine = leftFeedback[order.id] { feedback.append(mine) }
            return feedback
        }

        public func leaveFeedback(_ rating: Order.Feedback.Rating, comment: String, on order: Order) async throws {
            try authenticate()
            guard let demo = data.orders.first(where: { $0.order.id == order.id }) else { throw AccountError.notFound(order.title) }
            guard leftFeedback[order.id] == nil, !demo.feedback.contains(where: \.isMine) else {
                throw AccountError.refused(String(localized: "You already left feedback for this order."))
            }
            leftFeedback[order.id] = Order.Feedback(rating: rating, comment: comment, isMine: true, date: .now)
        }

        // MARK: Carts and wanted lists

        public func carts() async throws -> [Cart] {
            try authenticate()
            return data.carts.map(\.cart)
        }

        public func inventory(for cart: Cart, catalog: Catalog?) async throws -> (inventory: Inventory, report: ParseReport) {
            try authenticate()
            guard let demo = data.carts.first(where: { $0.cart.sellerID == cart.sellerID }) else { throw AccountError.notFound(cart.title) }
            let (lots, report) = DemoData.lots(demo.lots, catalog: catalog, withLotIDs: false)
            return (Inventory(lots: lots, currencyCode: demo.cart.currencyCode), report)
        }

        public func wantedLists() async throws -> [WantedList] {
            try authenticate()
            return data.wantedLists.map(\.list)
        }

        public func inventory(for wantedList: WantedList, catalog: Catalog?) async throws -> (inventory: Inventory, report: ParseReport) {
            try authenticate()
            guard let demo = data.wantedLists.first(where: { $0.list.id == wantedList.id }) else {
                throw AccountError.notFound(wantedList.title)
            }
            let (lots, report) = DemoData.lots(demo.lots, catalog: catalog, withLotIDs: false, isWanted: true)
            return (Inventory(lots: lots, currencyCode: DemoData.currencyCode), report)
        }
    }
}

// MARK: - Data

/// The demo account's price guides: made up around what the demo store charges (and by item type for anything else),
/// the same on every launch, so pricing tools work without BrickLink keys.
struct DemoPriceGuideProvider: BrickLink.PriceGuideProvider {
    let maxBatchSize = 100

    func priceGuides(for keys: [BrickLink.PriceGuide.Key], vatType: BrickLink.VatType) async throws
        -> [BrickLink.PriceGuide.Key: BrickLink.PriceGuide.Data] {
        Dictionary(keys.map { ($0, Self.priceGuide(for: $0)) }, uniquingKeysWith: { first, _ in first })
    }

    private static func priceGuide(for key: BrickLink.PriceGuide.Key) -> BrickLink.PriceGuide.Data {
        // The catalog may know a part without BrickLink's variant letter (3070b as 3070).
        let listed = DemoData.store.first {
            $0.type == key.itemTypeID && ($0.id == key.itemID || $0.id == key.itemID + "b") && $0.color == key.colorID
        }
        // What it would ask new.
        let asking = listed.map { $0.condition == .used ? $0.price / 0.65 : $0.price }
        // Not `hashValue`, which changes with every launch.
        let seed = key.itemID.unicodeScalars.reduce(Int(key.colorID)) { ($0 &* 31 &+ Int($1.value)) % 10_007 }
        let fallback = switch key.itemTypeID {
        case "M": 3.0
        case "S": 40.0
        default: 0.10
        }
        // 85% to 130% of the asking price, so suggested prices move both ways.
        let value = (asking ?? fallback) * (0.85 + Double(seed % 10) * 0.05)

        func stats(_ price: Double, lots: Int) -> BrickLink.PriceGuide.Stats {
            func rounded(_ factor: Double) -> Double { (price * factor * 1_000).rounded() / 1_000 }
            return .init(lots: lots, quantity: lots * 40, lowest: rounded(0.6), average: rounded(1.05),
                         quantityAverage: rounded(1), highest: rounded(1.8))
        }
        var data = BrickLink.PriceGuide.Data()
        data[.recentSales, .new] = stats(value, lots: 120 + seed % 300)
        data[.recentSales, .used] = stats(value * 0.65, lots: 60 + seed % 150)
        data[.current, .new] = stats(value * 1.15, lots: 200 + seed % 500)
        data[.current, .used] = stats(value * 0.75, lots: 90 + seed % 200)
        return data
    }
}

/// The demo account's contents, as plain values.
private struct DemoData {
    static let currencyCode = "USD"

    /// One lot: a BrickLink item (type + id) in a color, with what's known about it.
    struct LotSpec {
        var type: Character
        var id: String
        var name: String
        var color: UInt32
        var quantity: Int
        var price: Double
        var condition = BrickLink.Condition.new
        var remarks = ""
        var comments = ""
        var lotID: UInt32 = 0
        var have = 0
    }

    // Colors, by BrickLink id.
    static let colorNames: [UInt32: String] = [
        0: "(Not Applicable)", 1: "White", 2: "Tan", 3: "Yellow", 4: "Orange", 5: "Red", 6: "Green", 7: "Blue",
        11: "Black", 12: "Trans-Clear", 85: "Dark Bluish Gray", 86: "Light Bluish Gray", 88: "Reddish Brown",
    ]
    static let typeNames: [Character: String] = ["P": "Part", "M": "Minifigure", "S": "Set"]

    static func part(_ id: String, _ name: String, _ color: UInt32, _ quantity: Int, _ price: Double, _ remarks: String,
                     used: Bool = false, lotID: UInt32, comments: String = "") -> LotSpec {
        LotSpec(type: "P", id: id, name: name, color: color, quantity: quantity, price: price,
                condition: used ? .used : .new, remarks: remarks, comments: comments, lotID: lotID)
    }

    /// About 25 lots of common parts, minifigures and sets.
    static let store: [LotSpec] = [
        part("3001", "Brick 2 x 4", 5, 240, 0.12, "A01", lotID: 381_200_101),
        part("3001", "Brick 2 x 4", 1, 185, 0.11, "A01", lotID: 381_200_102),
        part("3001", "Brick 2 x 4", 11, 160, 0.10, "A01, C04", lotID: 381_200_103),
        part("3003", "Brick 2 x 2", 7, 120, 0.09, "A02", lotID: 381_200_104),
        part("3003", "Brick 2 x 2", 3, 95, 0.09, "A02", lotID: 381_200_105),
        part("3004", "Brick 1 x 2", 86, 310, 0.05, "A03", lotID: 381_200_106),
        part("3020", "Plate 2 x 4", 85, 140, 0.07, "B01", lotID: 381_200_107),
        part("3023", "Plate 1 x 2", 1, 420, 0.03, "B01", lotID: 381_200_108),
        part("3024", "Plate 1 x 1", 11, 600, 0.02, "B02", lotID: 381_200_109),
        part("3024", "Plate 1 x 1", 12, 280, 0.04, "B02", lotID: 381_200_110),
        part("3710", "Plate 1 x 4", 2, 150, 0.05, "B03, C02", lotID: 381_200_111),
        part("3666", "Plate 1 x 6", 6, 90, 0.08, "B03", lotID: 381_200_112),
        part("3034", "Plate 2 x 8", 4, 40, 0.18, "B04", lotID: 381_200_113),
        part("3069b", "Tile 1 x 2 with Groove", 11, 350, 0.04, "C01", lotID: 381_200_114),
        part("3070b", "Tile 1 x 1 with Groove", 1, 500, 0.03, "C01", lotID: 381_200_115),
        part("3005", "Brick 1 x 1", 3, 220, 0.04, "C02", lotID: 381_200_116),
        part("4073", "Plate, Round 1 x 1 Straight Side", 5, 480, 0.02, "C02", lotID: 381_200_117),
        part("54200", "Slope 30 1 x 1 x 2/3", 86, 260, 0.04, "C03", lotID: 381_200_118),
        part("3039", "Slope 45 2 x 2", 88, 75, 0.10, "C03", lotID: 381_200_119),
        part("2780", "Technic, Pin with Friction Ridges Lengthwise and Center Slots", 11, 900, 0.02, "D01", lotID: 381_200_120),
        part("3001", "Brick 2 x 4", 5, 60, 0.07, "A06", used: true, lotID: 381_200_121, comments: "Used, light play wear"),
        LotSpec(type: "M", id: "sw0001a", name: "Battle Droid", color: 0, quantity: 6, price: 2.75,
                remarks: "E01", lotID: 381_200_122),
        LotSpec(type: "M", id: "cty0001", name: "Police Officer", color: 0, quantity: 3, price: 3.40,
                condition: .used, remarks: "E01", lotID: 381_200_123),
        LotSpec(type: "S", id: "6020-1", name: "Magic Shop", color: 0, quantity: 1, price: 48.00, condition: .used,
                remarks: "F01", comments: "Complete with instructions", lotID: 381_200_124),
        LotSpec(type: "S", id: "10696-1", name: "Medium Creative Brick Box", color: 0, quantity: 2, price: 34.99,
                remarks: "F02", lotID: 381_200_125),
    ]

    /// A store lot, in another quantity.
    static func sold(_ index: Int, _ quantity: Int) -> LotSpec {
        var spec = store[index]
        spec.quantity = quantity
        return spec
    }

    struct DemoOrder {
        var order: BrickLink.Order
        var lots: [LotSpec]
        var feedback: [BrickLink.Order.Feedback] = []
    }

    struct DemoCart {
        var cart: BrickLink.Cart
        var lots: [LotSpec]
    }

    struct DemoWantedList {
        var list: BrickLink.WantedList
        var lots: [LotSpec]
    }

    struct Buyer {
        var name: String
        var fullName: String
        var country: String
        var address: String
        var phone: String
    }

    let today: BrickLink.Day

    var orders: [DemoOrder] {
        let buyers = [
            Buyer(name: "brickfan_ca", fullName: "Emma Tremblay", country: "CA",
                  address: "48 Rue Saint-Paul\nMontréal QC H2Y 1H3\nCanada", phone: "+1 514 555 0142"),
            Buyer(name: "mocbuilder", fullName: "Jacob Miller", country: "US",
                  address: "1210 Maple Avenue\nPortland OR 97205\nUnited States", phone: "+1 503 555 0198"),
            Buyer(name: "steine_sammler", fullName: "Lukas Schmidt", country: "DE",
                  address: "Bergstraße 12\n80331 München\nGermany", phone: "+49 89 5550 1234"),
            Buyer(name: "plate_and_tile", fullName: "Olivia Brown", country: "GB",
                  address: "22 Kings Road\nBrighton BN1 1NA\nUnited Kingdom", phone: "+44 1273 555 019"),
            Buyer(name: "modular_mike", fullName: "Jack Wilson", country: "AU",
                  address: "5 Harbour Street\nSydney NSW 2000\nAustralia", phone: "+61 2 5550 1188"),
            Buyer(name: "lego_nl", fullName: "Sanne de Vries", country: "NL",
                  address: "Prinsengracht 101\n1015 DS Amsterdam\nNetherlands", phone: "+31 20 555 0167"),
            Buyer(name: "classic_space", fullName: "Noah Johnson", country: "US",
                  address: "77 Ocean Drive\nMiami FL 33139\nUnited States", phone: "+1 305 555 0110"),
            Buyer(name: "brique_fr", fullName: "Chloé Martin", country: "FR",
                  address: "9 Rue de Rivoli\n75004 Paris\nFrance", phone: "+33 1 55 50 12 34"),
        ]
        let received: [(BrickLink.Order.Status, Int, [LotSpec], Double)] = [
            (.pending, 0, [Self.sold(0, 40), Self.sold(7, 100), Self.sold(16, 60)], 0),
            (.updated, 1, [Self.sold(21, 2), Self.sold(13, 50)], 0),
            (.processing, 1, [Self.sold(4, 24), Self.sold(10, 30), Self.sold(17, 40)], 0),
            (.ready, 2, [Self.sold(23, 1)], 12.50),
            // Seven lots in seven bins, listed out of walking order: the pick walk starts at lot 2 (A01), then lot 3 (A02).
            (.paid, 2, [Self.sold(5, 60), Self.sold(7, 100), Self.sold(0, 40), Self.sold(3, 24), Self.sold(13, 50),
                        Self.sold(16, 60), Self.sold(21, 2)], 6.75),
            (.packed, 4, [Self.sold(5, 60), Self.sold(19, 200)], 5.20),
            (.shipped, 6, [Self.sold(24, 1), Self.sold(22, 1)], 14.80),
            (.completed, 12, [Self.sold(3, 40), Self.sold(11, 20), Self.sold(18, 16)], 4.90),
        ]
        var orders = received.enumerated().map { index, entry in
            let (status, daysAgo, lots, shipping) = entry
            let buyer = buyers[index]
            var order = BrickLink.Order(id: String(31_800_363 + index * 7), kind: .received, date: today.adding(days: -daysAgo))
            order.lastUpdated = today.adding(days: -max(daysAgo - 1, 0))
            order.otherParty = buyer.name
            order.status = status
            order.countryCode = buyer.country
            order.address = "\(buyer.fullName)\n\(buyer.address)"
            order.phone = buyer.phone
            order.paymentMethod = "PayPal"
            if [.paid, .packed, .shipped, .completed].contains(status) {
                order.paymentStatus = "Completed"
                order.paymentDate = order.lastUpdated
            } else {
                order.paymentStatus = "None"
            }
            if status == .shipped || status == .completed { order.trackingNumbers = "LX\(482_100_300 + index)CA" }
            if index == 1 { order.remarks = "Please pack the minifigures separately. Thanks!" }
            Self.total(&order, lots: lots, shipping: shipping)
            // The shipped order's buyer has left feedback; the completed one has feedback both ways.
            var feedback: [BrickLink.Order.Feedback] = []
            if status == .shipped || status == .completed {
                feedback.append(.init(rating: .praise, comment: "Fast shipping and well packed. Thank you!", isMine: false))
            }
            if status == .completed { feedback.append(.init(rating: .praise, comment: "Great buyer, quick payment!", isMine: true)) }
            return DemoOrder(order: order, lots: lots, feedback: feedback)
        }

        let placed: [(String, String, Int, BrickLink.Order.Status, [LotSpec], Double)] = [
            ("bricks_and_more", "US", 3, .shipped, [
                LotSpec(type: "P", id: "3001", name: "Brick 2 x 4", color: 7, quantity: 200, price: 0.09),
                LotSpec(type: "P", id: "3023", name: "Plate 1 x 2", color: 85, quantity: 300, price: 0.03),
            ], 9.95),
            ("nordic_bricks", "SE", 20, .received, [
                LotSpec(type: "S", id: "21318-1", name: "Tree House", color: 0, quantity: 1, price: 189.00, condition: .used),
            ], 24.00),
        ]
        orders += placed.enumerated().map { index, entry in
            let (seller, country, daysAgo, status, lots, shipping) = entry
            var order = BrickLink.Order(id: String(29_301_115 + index * 13), kind: .placed, date: today.adding(days: -daysAgo))
            order.lastUpdated = today.adding(days: -max(daysAgo - 2, 0))
            order.otherParty = seller
            order.status = status
            order.countryCode = country
            order.paymentMethod = "PayPal"
            order.paymentStatus = "Completed"
            order.paymentDate = order.date
            order.trackingNumbers = status == .shipped ? "9400 1000 0000 0000 0000 \(10 + index)" : ""
            Self.total(&order, lots: lots, shipping: shipping)
            return DemoOrder(order: order, lots: lots)
        }
        return orders
    }

    /// Fills in an order's counts and money from its lots.
    static func total(_ order: inout BrickLink.Order, lots: [LotSpec], shipping: Double) {
        let subtotal = (lots.reduce(0) { $0 + $1.price * Double($1.quantity) } * 100).rounded() / 100
        order.lotCount = lots.count
        order.itemCount = lots.reduce(0) { $0 + $1.quantity }
        order.subtotal = subtotal
        order.shipping = shipping
        order.grandTotal = subtotal + shipping
        order.finalTotal = order.grandTotal
        order.currencyCode = currencyCode
        order.paymentCurrencyCode = currencyCode
    }

    var carts: [DemoCart] {
        let carts: [(Int, String, String, Bool, String, Int, [LotSpec])] = [
            (184_220, "greybricks", "Grey Brick Depot", true, "US", 1, [
                LotSpec(type: "P", id: "3001", name: "Brick 2 x 4", color: 86, quantity: 100, price: 0.10),
                LotSpec(type: "P", id: "3020", name: "Plate 2 x 4", color: 86, quantity: 80, price: 0.06),
                LotSpec(type: "P", id: "3069b", name: "Tile 1 x 2 with Groove", color: 85, quantity: 150, price: 0.04),
            ]),
            (311_045, "figurehead", "Figure Head Minifigs", false, "DE", 5, [
                LotSpec(type: "M", id: "sw0001a", name: "Battle Droid", color: 0, quantity: 4, price: 2.20),
                LotSpec(type: "P", id: "4073", name: "Plate, Round 1 x 1 Straight Side", color: 12, quantity: 200, price: 0.03),
            ]),
        ]
        return carts.map { sellerID, seller, store, domestic, country, daysAgo, lots in
            var cart = BrickLink.Cart(sellerID: sellerID)
            cart.sellerName = seller
            cart.storeName = store
            cart.isDomestic = domestic
            cart.countryCode = country
            cart.lastUpdated = today.adding(days: -daysAgo)
            cart.currencyCode = Self.currencyCode
            cart.lotCount = lots.count
            cart.itemCount = lots.reduce(0) { $0 + $1.quantity }
            cart.total = (lots.reduce(0) { $0 + $1.price * Double($1.quantity) } * 100).rounded() / 100
            return DemoCart(cart: cart, lots: lots)
        }
    }

    var wantedLists: [DemoWantedList] {
        func wanted(_ type: Character, _ id: String, _ name: String, _ color: UInt32, _ quantity: Int, have: Int = 0,
                    maxPrice: Double = 0) -> LotSpec {
            LotSpec(type: type, id: id, name: name, color: color, quantity: quantity, price: maxPrice, condition: .any, have: have)
        }
        let lists: [(Int, String, String, [LotSpec])] = [
            (2_041_118, "Castle MOC", "Gatehouse and walls", [
                wanted("P", "3001", "Brick 2 x 4", 86, 300, have: 120),
                wanted("P", "3004", "Brick 1 x 2", 85, 250, have: 250),
                wanted("P", "3039", "Slope 45 2 x 2", 88, 40, maxPrice: 0.12),
                wanted("P", "3062b", "Brick, Round 1 x 1 Open Stud", 2, 60, have: 15),
            ]),
            (2_041_119, "Restock", "Store bestsellers", [
                wanted("P", "3024", "Plate 1 x 1", 1, 1_000, maxPrice: 0.02),
                wanted("P", "54200", "Slope 30 1 x 1 x 2/3", 11, 500, maxPrice: 0.03),
                wanted("P", "2780", "Technic, Pin with Friction Ridges Lengthwise and Center Slots", 11, 2_000),
            ]),
        ]
        return lists.map { id, name, description, lots in
            var list = BrickLink.WantedList(id: id)
            list.name = name
            list.description = description
            list.lotCount = lots.count
            list.itemCount = lots.reduce(0) { $0 + $1.quantity }
            list.itemLeftCount = lots.reduce(0) { $0 + max($1.quantity - $1.have, 0) }
            list.filled = list.itemCount == 0 ? 0 : Double(list.itemCount - list.itemLeftCount) / Double(list.itemCount)
            return DemoWantedList(list: list, lots: lots)
        }
    }

    /// The specs as lots, resolved with `catalog` when there is one.
    static func lots(_ specs: [LotSpec], catalog: BrickLink.Catalog?, withLotIDs: Bool,
                     isWanted: Bool = false) -> ([BrickLink.Lot], BrickLink.ParseReport) {
        var report = BrickLink.ParseReport()
        let lots = specs.map { spec in
            var raw = BrickLink.RawReference(itemTypeID: spec.type, itemID: spec.id, colorID: spec.color)
            raw.itemName = spec.name
            raw.itemTypeName = typeNames[spec.type] ?? ""
            raw.colorName = colorNames[spec.color] ?? ""
            var lot = BrickLink.Lot(reference: .unresolved(raw))
            lot.quantity = spec.quantity
            lot.price = spec.price
            lot.condition = spec.condition
            lot.remarks = spec.remarks
            lot.comments = spec.comments
            lot.have = spec.have
            if spec.type == "S" { lot.subCondition = .complete }
            if withLotIDs { lot.lotID = spec.lotID }
            if let catalog { report.count(catalog.resolve(&lot, allowsAnyColor: isWanted)) }
            return lot
        }
        return (lots, report)
    }
}
