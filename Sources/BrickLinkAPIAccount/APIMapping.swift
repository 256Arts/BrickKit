import BrickLinkAPI
import BrickWorkspace
import Foundation

/// Store API replies as BrickKit values.
enum APIMapping {
    /// BrickLink's calendar: order days are New York days.
    static let timeZone = TimeZone(identifier: "America/New_York")!

    // MARK: Lots

    /// A store lot.
    static func lot(_ item: StoreInventoryItem, catalog: BrickLink.Catalog?, report: inout BrickLink.ParseReport) -> BrickLink.Lot {
        var lot = lot(item.item, colorID: item.colorId, colorName: item.colorName, catalog: catalog, report: &report)
        lot.quantity = item.quantity
        lot.condition = item.condition
        lot.subCondition = subCondition(item.completeness)
        lot.price = item.unitPrice.value
        lot.comments = text(item.description)
        lot.remarks = text(item.remarks)
        lot.bulkQuantity = max(item.bulk ?? 1, 1)
        lot.sale = item.saleRate ?? 0
        lot.tierPrices = BrickLink.TierPrices(
            .init(quantity: item.tierQuantity1 ?? 0, price: item.tierPrice1?.value ?? 0),
            .init(quantity: item.tierQuantity2 ?? 0, price: item.tierPrice2?.value ?? 0),
            .init(quantity: item.tierQuantity3 ?? 0, price: item.tierPrice3?.value ?? 0))
        lot.retain = item.isRetain ?? false
        if item.isStockRoom == true {
            lot.stockroom = BrickLink.Stockroom(rawValue: item.stockRoomId?.lowercased() ?? "") ?? .a
        }
        lot.cost = item.myCost?.value ?? 0
        lot.customWeight = item.myWeight?.value ?? 0
        lot.lotID = UInt32(clamping: max(item.inventoryId, 0))
        lot.dateAdded = item.dateCreated
        return lot
    }

    /// A lot of an order, at the unit price paid (after tier prices).
    static func lot(_ item: OrderItem, catalog: BrickLink.Catalog?, report: inout BrickLink.ParseReport) -> BrickLink.Lot {
        var lot = lot(item.item, colorID: item.colorId, colorName: item.colorName, catalog: catalog, report: &report)
        lot.quantity = item.quantity
        lot.condition = item.condition
        lot.subCondition = subCondition(item.completeness)
        lot.price = (item.unitPriceFinal ?? item.unitPrice).value
        lot.comments = text(item.description)
        lot.remarks = text(item.remarks)
        lot.customWeight = item.weight?.value ?? 0
        lot.lotID = UInt32(clamping: max(item.inventoryId ?? 0, 0))
        return lot
    }

    /// A lot of `reference`, resolved with `catalog` if there is one (counted in `report`).
    private static func lot(_ reference: BrickLinkAPI.ItemReference, colorID: Int, colorName: String?, catalog: BrickLink.Catalog?,
                            report: inout BrickLink.ParseReport) -> BrickLink.Lot {
        var raw = BrickLink.RawReference(itemTypeID: reference.typeID, itemID: reference.no,
                                         colorID: colorID >= 0 ? UInt32(clamping: colorID) : BrickLink.Color.invalidID)
        raw.itemName = text(reference.name)
        raw.itemTypeName = typeName(reference.type)
        if let category = reference.categoryId, category >= 0 { raw.categoryID = UInt32(clamping: category) }
        raw.colorName = text(colorName)
        var lot = BrickLink.Lot(reference: .unresolved(raw))
        if let catalog { report.count(catalog.resolve(&lot)) }
        return lot
    }

    /// `C`/`B`/`S` (sets only).
    static func subCondition(_ completeness: String?) -> BrickLink.SubCondition {
        switch completeness?.uppercased() {
        case "C": .complete
        case "B": .incomplete
        case "S": .sealed
        default: .none
        }
    }

    /// `ORIGINAL_BOX` → "Original Box".
    static func typeName(_ apiType: String) -> String {
        apiType.split(separator: "_").map { $0.prefix(1).uppercased() + $0.dropFirst().lowercased() }.joined(separator: " ")
    }

    // MARK: Orders

    /// An order from its details, or from a list summary (which lacks shipping, address and most costs).
    static func order(_ summary: OrderSummary, kind: BrickLink.Order.Kind) -> BrickLink.Order {
        var order = BrickLink.Order(id: String(summary.orderId), kind: kind, date: BrickLink.Day(summary.dateOrdered, in: timeZone))
        order.lastUpdated = summary.dateStatusChanged.map { BrickLink.Day($0, in: timeZone) }
        order.otherParty = text(kind == .received ? summary.buyerName : summary.sellerName)
        order.status = .init(brickLink: summary.status)

        let cost = summary.cost
        func amount(_ value: KeyPath<OrderSummary.Cost, APIDecimal?>) -> Double { cost?[keyPath: value]?.value ?? 0 }
        order.subtotal = amount(\.subtotal)
        order.shipping = amount(\.shipping)
        order.insurance = amount(\.insurance)
        order.additionalCharge1 = amount(\.etc1)
        order.additionalCharge2 = amount(\.etc2)
        order.credit = amount(\.credit)
        order.coupon = amount(\.coupon)
        // BrickLink's grand total includes the tax it collects; its final total doesn't. The model's grand total
        // is before that tax and its final total is what the buyer pays.
        let collected = amount(\.salestaxCollectedByBl)
        let grandTotal = amount(\.grandTotal)
        order.finalTotal = grandTotal
        order.grandTotal = cost?.finalTotal?.value ?? grandTotal - collected
        if summary.salestaxCollectedByBl == true || collected > 0 {
            order.salesTax = collected
            order.vatCollectedByBrickLink = amount(\.vatAmount)
        } else {
            order.vatChargedBySeller = amount(\.vatAmount)
        }
        if let code = cost?.currencyCode, !code.isEmpty { order.currencyCode = code }
        order.paymentCurrencyCode = [summary.dispCost?.currencyCode, summary.payment?.currencyCode]
            .compactMap { $0 }.first { !$0.isEmpty } ?? order.currencyCode

        order.lotCount = summary.uniqueCount
        order.itemCount = summary.totalCount
        order.paymentMethod = text(summary.payment?.method)
        order.paymentStatus = text(summary.payment?.status)
        order.paymentDate = summary.payment?.datePaid.map { BrickLink.Day($0, in: timeZone) }
        order.remarks = text(summary.remarks)
        order.trackingNumbers = text(summary.shipping?.trackingNo)
        order.countryCode = countryCode(summary.shipping?.address?.countryCode)
        if let contact = contact(summary) {
            order.address = contact.address
            order.phone = contact.phone
        }
        return order
    }

    /// BrickLink says `UK` for the United Kingdom.
    static func countryCode(_ code: String?) -> String {
        let code = code?.trimmingCharacters(in: .whitespaces).uppercased() ?? ""
        return code == "UK" ? "GB" : code
    }

    /// Feedback on an order of `kind`: the member's own is the rating of the buyer on a received order, of the
    /// seller on a placed one.
    static func feedback(_ feedback: Feedback, kind: BrickLink.Order.Kind) -> BrickLink.Order.Feedback {
        let aboutSeller = feedback.ratingOfBs?.uppercased() == "S"
        return BrickLink.Order.Feedback(rating: BrickLink.Order.Feedback.Rating(rawValue: feedback.rating.rawValue) ?? .neutral,
                                        comment: feedback.comment ?? "", isMine: kind == .received ? !aboutSeller : aboutSeller,
                                        date: feedback.dateRated)
    }

    /// The shipping address (name first) and phone; `nil` when the reply has no address.
    static func contact(_ summary: OrderSummary) -> (address: String, phone: String)? {
        guard let address = summary.shipping?.address else { return nil }
        let name = text(address.name?.full).nonEmpty
            ?? [text(address.name?.first), text(address.name?.last)].filter { !$0.isEmpty }.joined(separator: " ").nonEmpty
        var lines: [String]
        if let full = text(address.full).nonEmpty {
            lines = full.components(separatedBy: .newlines)
        } else {
            let cityLine = [text(address.city), text(address.state), text(address.postalCode)].filter { !$0.isEmpty }.joined(separator: " ")
            lines = [text(address.address1), text(address.address2), cityLine, countryCode(address.countryCode)]
        }
        lines = lines.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if let name, lines.first?.caseInsensitiveCompare(name) != .orderedSame { lines.insert(name, at: 0) }
        guard !lines.isEmpty else { return nil }
        return (lines.joined(separator: "\n"), text(address.phoneNumber))
    }

    // MARK: Text

    /// API text with BrickLink's HTML entities (`&amp;`, `&#40;`) decoded.
    static func text(_ value: String?) -> String {
        guard let value, value.contains("&") else { return value ?? "" }
        var result = ""
        var rest = value[...]
        while let amp = rest.firstIndex(of: "&") {
            result += rest[..<amp]
            let after = rest[amp...]
            if let semicolon = after.prefix(12).firstIndex(of: ";"), let decoded = entity(after[after.index(after: amp) ..< semicolon]) {
                result.append(decoded)
                rest = after[after.index(after: semicolon)...]
            } else {
                result.append("&")
                rest = after.dropFirst()
            }
        }
        return result + rest
    }

    private static func entity(_ name: Substring) -> Character? {
        switch name {
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos": return "'"
        case "nbsp": return "\u{A0}"
        default:
            guard name.hasPrefix("#") else { return nil }
            let digits = name.dropFirst()
            let value = digits.first == "x" || digits.first == "X" ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
            return value.flatMap(Unicode.Scalar.init).map(Character.init)
        }
    }
}

extension String {
    fileprivate var nonEmpty: String? { isEmpty ? nil : self }
}
