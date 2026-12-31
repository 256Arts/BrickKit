import BrickCore
import Foundation

extension BrickLink {
    /// A change to an inventory, as a value: the one operation layer the app, App Intents and MCP share.
    ///
    /// Edits are `Codable` (decode with `userInfo[.brickLinkCatalog]` to resolve items and colors), so an
    /// intent or tool decodes the edit it was given and applies it. Apply with `Inventory.apply(_:)`; it checks
    /// every lot before changing any and throws `InventoryEditError` when the edit can't apply as a whole.
    public enum InventoryEdit: Hashable, Sendable, Codable {
        // MARK: Field edits

        /// Changes a number field of `lots` (see `LotField.numberLimits`).
        case modify(field: LotField, operation: NumericOperation, lots: Set<Lot.ID>)
        /// Sets a number field of each listed lot to its own value (e.g. suggested prices).
        case assign(field: LotField, values: LotNumbers)
        /// Changes a free-text field (reserved, remarks, comments, marker) of `lots`;
        /// tag operations split and join with `separator`.
        case editText(field: LotField, operation: TextOperation, lots: Set<Lot.ID>, separator: String = Lot.tagSeparator)
        /// Sets non-numeric values (item, color, status, condition…) on `lots`.
        case set(values: [LotValue], lots: Set<Lot.ID>)
        /// Puts these lot values in place of the lots with the same ids (an edited copy of a lot, e.g. from a
        /// form). Lots that are no longer in the inventory are skipped.
        case replace(lots: [Lot])

        // MARK: Lots

        /// Appends lots (with fresh identities); with a policy, a lot that matches an existing one is combined
        /// into the last such lot instead.
        case add(lots: [Lot], consolidatingWith: MergePolicy? = nil)
        /// Inserts lots (with fresh identities) after a lot, or at the start for `nil`.
        case insert(lots: [Lot], after: Lot.ID?)
        case remove(lots: Set<Lot.ID>)
        /// Places a copy after each lot.
        case duplicate(lots: Set<Lot.ID>)
        /// Relocates whole collection lots, or a positive quantity from one lot. A partial move
        /// creates a separate lot; even at a shared destination we never discard lot-specific data.
        case moveToLocation(lots: Set<Lot.ID>, to: String, quantity: Int? = nil)

        // MARK: Combining

        /// Combines lots of the same stock (`Lot.matchKey`), within each location for collections.
        case consolidate(lots: [Lot.ID], into: ConsolidationDestination, policy: MergePolicy, keepEmptyLots: Bool = false)
        /// Merges fields from matching `sources` into `lots` (all lots for `nil`); quantities stay.
        case copyFields(from: [Lot], policy: MergePolicy, lots: Set<Lot.ID>? = nil)
        /// Takes the items of `sources` out of matching lots, fullest first; what's missing becomes negative.
        case subtract(lots: [Lot])
        /// Replaces each lot of an item with an inventory by the item's parts.
        case partOut(lots: Set<Lot.ID>, options: PartOutOptions)

        // MARK: Money

        /// Spreads a total cost over `lots` as unit costs, in proportion to `share`.
        case spreadCost(amount: Double, lots: Set<Lot.ID>, share: CostShare = .value)
        /// Converts every amount at `rate` (new currency per old) and records the new currency.
        case changeCurrency(to: String, rate: Double)

        // MARK: Bookkeeping

        /// Makes the current values of `lots` (all lots for `nil`) the difference base.
        case resetDifferenceBase(lots: Set<Lot.ID>? = nil)
        /// Several edits as one: they apply in order, and if one throws none of them apply.
        case group(edits: [InventoryEdit], name: String)
    }

    /// A non-numeric lot value an edit sets.
    public enum LotValue: Hashable, Sendable, Codable {
        case item(to: Item)
        case color(to: ColorChoice)
        case status(to: Status)
        case condition(to: Condition)
        case subCondition(to: SubCondition)
        case retain(to: Bool)
        case stockroom(to: Stockroom)
        case markerColor(to: RGBA?)

        /// The column the value shows in.
        public var field: LotField {
            switch self {
            case .item: .itemID
            case .color: .color
            case .status: .status
            case .condition, .subCondition: .condition
            case .retain: .retain
            case .stockroom: .stockroom
            case .markerColor: .marker
            }
        }

        func write(to lot: inout Lot) {
            switch self {
            case let .item(item): lot.change(to: item)
            case let .color(choice): lot.setColor(choice)
            case let .status(status): lot.status = status
            case let .condition(condition): lot.condition = condition
            case let .subCondition(subCondition): lot.subCondition = subCondition
            case let .retain(retain): lot.retain = retain
            case let .stockroom(stockroom): lot.stockroom = stockroom
            case let .markerColor(color): lot.markerColor = color
            }
        }
    }

    /// Which lot a consolidated group ends up in.
    public enum ConsolidationDestination: Hashable, Sendable, Codable {
        /// The group's first lot in the order the ids were given.
        case firstGiven
        case lastGiven
        /// The group's lot that comes first in the inventory.
        case earliestInInventory
        case latestInInventory
        /// The group's fullest lot (the earlier one on a tie).
        case largestQuantity
        /// The group's first lot among these; groups without one are left alone.
        case picked(lots: Set<Lot.ID>)
    }

    /// What a spread cost is divided by.
    public enum CostShare: String, Hashable, Sendable, Codable, CaseIterable {
        /// Each lot's total price.
        case value
        /// Each lot's total weight.
        case weight
        /// Each lot's item count (the same unit cost for every item).
        case quantity
    }

    public enum InventoryEditError: LocalizedError, Hashable, Sendable {
        /// The field can't take this kind of edit (read-only, or not a number/text field).
        case notEditable(LotField)
        /// The operation makes no sense for the field (dividing by 0, rounding a count…).
        case invalidOperation(NumericOperation, LotField)
        /// `lots` lots would end up outside what the field accepts.
        case outOfRange(LotField, lots: Int, limits: ClosedRange<Double>)
        /// `lots` lots hold a count that doesn't divide by `divisor`.
        case notDivisible(LotField, lots: Int, divisor: Int)
        case invalidAmount(Double)
        case invalidExchangeRate(String)
        case invalidLocationMove
        case invalidMoveQuantity

        public var errorDescription: String? {
            switch self {
            case let .notEditable(field):
                String(localized: "\(field.title) can’t be changed this way.")
            case let .invalidOperation(_, field):
                String(localized: "That change doesn’t apply to \(field.title).")
            case let .outOfRange(field, lots, limits):
                String(localized: "\(lots) lots would get a \(field.title) outside \(limits.lowerBound.formatted())–\(limits.upperBound.formatted()).")
            case let .notDivisible(field, lots, divisor):
                String(localized: "\(lots) lots have a \(field.title) that isn’t a multiple of \(divisor).")
            case let .invalidAmount(amount):
                String(localized: "\(amount.formatted()) isn’t a valid amount.")
            case let .invalidExchangeRate(code):
                String(localized: "The exchange rate to \(code) isn’t valid.")
            case .invalidLocationMove:
                String(localized: "Select lots in a collection to move them to another location.")
            case .invalidMoveQuantity:
                String(localized: "Choose a quantity between 1 and the number of items in a single lot.")
            }
        }
    }
}

extension BrickLink.InventoryEdit {
    /// What an edit did.
    public struct Result: Hashable, Sendable {
        /// Lots whose values changed, plus lots inserted or removed.
        public var changedLots = 0
        /// Lots in scope the edit didn't apply to (e.g. no value to work from).
        public var skippedLots = 0
        public var insertedLots: [BrickLink.Lot.ID] = []
        /// Something beyond lot values changed (currency, difference base).
        public var changedInventory = false

        public init(changedLots: Int = 0, skippedLots: Int = 0, insertedLots: [BrickLink.Lot.ID] = [], changedInventory: Bool = false) {
            self.changedLots = changedLots
            self.skippedLots = skippedLots
            self.insertedLots = insertedLots
            self.changedInventory = changedInventory
        }

        public var isEmpty: Bool { changedLots == 0 && insertedLots.isEmpty && !changedInventory }

        static func + (a: Self, b: Self) -> Self {
            Self(changedLots: a.changedLots + b.changedLots, skippedLots: a.skippedLots + b.skippedLots,
                 insertedLots: a.insertedLots + b.insertedLots, changedInventory: a.changedInventory || b.changedInventory)
        }
    }

    /// A name for the undo menu.
    public var actionName: String {
        switch self {
        case let .modify(field, operation, _):
            switch operation {
            case .round: String(localized: "Round \(field.title)")
            default: String(localized: "Change \(field.title)")
            }
        case let .assign(field, _): String(localized: "Set \(field.title)")
        case let .editText(field, operation, _, _):
            switch operation {
            case .set: String(localized: "Change \(field.title)")
            case .add: String(localized: "Add to \(field.title)")
            case .remove: String(localized: "Remove from \(field.title)")
            }
        case let .set(values, _):
            values.count == 1 ? String(localized: "Change \(values[0].field.title)") : String(localized: "Change Lots")
        case .replace: String(localized: "Edit Lots")
        case let .add(lots, policy):
            policy != nil ? String(localized: "Add and Consolidate Lots")
                : lots.count == 1 ? String(localized: "Add Lot") : String(localized: "Add Lots")
        case let .insert(lots, _): lots.count == 1 ? String(localized: "Add Lot") : String(localized: "Add Lots")
        case let .remove(ids): ids.count == 1 ? String(localized: "Delete Lot") : String(localized: "Delete Lots")
        case let .duplicate(ids): ids.count == 1 ? String(localized: "Duplicate Lot") : String(localized: "Duplicate Lots")
        case .moveToLocation: String(localized: "Move to Location")
        case .consolidate: String(localized: "Consolidate Lots")
        case .copyFields: String(localized: "Copy Fields")
        case .subtract: String(localized: "Subtract Items")
        case .partOut: String(localized: "Part Out")
        case .spreadCost: String(localized: "Spread Cost")
        case .changeCurrency: String(localized: "Change Currency")
        case .resetDifferenceBase: String(localized: "Reset Differences")
        case let .group(_, name): name
        }
    }
}

// MARK: - Applying

extension BrickLink.Inventory {
    public typealias Edit = BrickLink.InventoryEdit
    private typealias EditError = BrickLink.InventoryEditError

    /// Applies `edit`. Throws before changing anything when it can't apply as a whole.
    @discardableResult
    public mutating func apply(_ edit: Edit) throws -> Edit.Result {
        switch edit {
        case let .modify(field, operation, ids):
            try operation.validate(for: field)
            let currencyCode = currencyCode
            return try changeNumbers(field, in: ids, skipsUnusedTiers: operation.isRelativeToCurrentValue) { current, row in
                operation.outcome(current, field: field, row: row, currencyCode: currencyCode)
            }
        case let .assign(field, numbers):
            return try changeNumbers(field, in: Set(numbers.values.keys), skipsUnusedTiers: false) { _, row in
                numbers.values[row.lot.id].map { .value($0) } ?? .skip
            }
        case let .editText(field, operation, ids, separator):
            guard field.isEditable, field.kind == .text else { throw EditError.notEditable(field) }
            return changeLots(ids) { lot, row in
                field.setText(operation.applied(to: field.text(row) ?? "", separator: separator), on: &lot)
            }
        case let .set(values, ids):
            return changeLots(ids) { lot, _ in for value in values { value.write(to: &lot) } }
        case let .replace(newLots):
            let byID = Dictionary(newLots.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
            var result = changeLots(Set(byID.keys)) { lot, _ in lot = byID[lot.id]! }
            result.skippedLots = byID.count - lots.count { byID[$0.id] != nil }
            return result
        case let .add(newLots, policy):
            return add(newLots, consolidatingWith: policy)
        case let .insert(newLots, after):
            let fresh = newLots.map(Self.prepareNew)
            let position = after.map { id in lots.firstIndex { $0.id == id }.map { $0 + 1 } ?? lots.endIndex } ?? lots.startIndex
            lots.insert(contentsOf: fresh, at: position)
            return Edit.Result(changedLots: fresh.count, insertedLots: fresh.map(\.id))
        case let .remove(ids):
            let count = lots.count
            lots.removeAll { ids.contains($0.id) }
            return Edit.Result(changedLots: count - lots.count)
        case let .duplicate(ids):
            var copies: [BrickLink.Lot.ID] = []
            lots = lots.flatMap { lot -> [BrickLink.Lot] in
                guard ids.contains(lot.id) else { return [lot] }
                var copy = lot.duplicated()
                copy.dateAdded = .now
                copies.append(copy.id)
                return [lot, copy]
            }
            return Edit.Result(changedLots: copies.count, insertedLots: copies)
        case let .moveToLocation(ids, destination, quantity):
            return try moveToLocation(ids, to: destination, quantity: quantity)
        case let .consolidate(ids, destination, policy, keepEmptyLots):
            return consolidate(ids, into: destination, policy: policy, keepEmptyLots: keepEmptyLots)
        case let .copyFields(sources, policy, ids):
            return copyFields(from: sources, policy: policy, into: ids)
        case let .subtract(sources):
            return subtract(sources)
        case let .partOut(ids, options):
            return partOut(ids, options: options)
        case let .spreadCost(amount, ids, share):
            return try spreadCost(amount, over: ids, by: share)
        case let .changeCurrency(code, rate):
            return try changeCurrency(to: code, rate: rate)
        case let .resetDifferenceBase(ids):
            return resetDifferenceBase(of: ids)
        case let .group(edits, _):
            var copy = self
            var result = Edit.Result()
            for edit in edits { result = result + (try copy.apply(edit)) }
            self = copy
            return result
        }
    }

    private mutating func moveToLocation(_ ids: Set<BrickLink.Lot.ID>, to destination: String, quantity: Int?) throws -> Edit.Result {
        guard purpose == .collection else { throw EditError.invalidLocationMove }
        let indices = lots.indices.filter { ids.contains(lots[$0].id) }
        guard indices.count == ids.count else { throw EditError.invalidLocationMove }
        let location = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        if let quantity {
            guard indices.count == 1, let i = indices.first, quantity > 0, quantity <= lots[i].quantity else {
                throw EditError.invalidMoveQuantity
            }
            guard lots[i].collectionLocation != location else { return Edit.Result() }
            if quantity < lots[i].quantity {
                var moved = lots[i].duplicated()
                moved.collectionLocation = location
                moved.quantity = quantity
                // Have can survive a change of purpose. Transfer on-hand units, not a copy of the count.
                moved.have = min(moved.have, quantity)
                lots[i].quantity -= quantity
                lots[i].have -= moved.have
                lots.append(moved)
                return Edit.Result(changedLots: 2, insertedLots: [moved.id])
            }
        }
        var changed = 0
        for i in indices where lots[i].collectionLocation != location {
            lots[i].collectionLocation = location
            changed += 1
        }
        return Edit.Result(changedLots: changed)
    }

    /// Runs `change` on each lot in `ids` (in inventory order) and counts the lots it changed.
    private mutating func changeLots(_ ids: Set<BrickLink.Lot.ID>,
                                     _ change: (inout BrickLink.Lot, BrickLink.Inventory.Row) -> Void) -> Edit.Result {
        var changed = 0
        for i in lots.indices where ids.contains(lots[i].id) {
            var lot = lots[i]
            change(&lot, Row(lot: lot, index: i, base: differenceBase[lot.id]))
            if lot != lots[i] {
                lots[i] = lot
                changed += 1
            }
        }
        return Edit.Result(changedLots: changed)
    }

    /// Works out every lot's new value first and throws if any is out of bounds; only then writes them.
    private mutating func changeNumbers(_ field: BrickLink.LotField, in ids: Set<BrickLink.Lot.ID>,
                                        skipsUnusedTiers: Bool,
                                        _ newValue: (Double, Row) -> BrickLink.NumericOperation.Outcome) throws -> Edit.Result {
        guard field.isEditable, let limits = field.numberLimits else { throw EditError.notEditable(field) }
        var writes: [(index: Int, value: Double)] = []
        var skipped = 0, outOfRange = 0, indivisible = 0, divisor = 0
        for i in lots.indices where ids.contains(lots[i].id) {
            let row = Row(lot: lots[i], index: i, base: differenceBase[lots[i].id])
            if skipsUnusedTiers, let tier = field.tierQuantityField, tier.number(row) == 0 { skipped += 1; continue }
            guard let current = field.number(row) else { skipped += 1; continue }
            switch newValue(current, row) {
            case .skip: skipped += 1
            case let .indivisible(n):
                indivisible += 1
                divisor = n
            case var .value(value):
                if limits.isWhole { value = value.rounded() }
                guard field.allows(value, base: row.base) else { outOfRange += 1; continue }
                if value != current { writes.append((i, value)) }
            }
        }
        if indivisible > 0 {
            throw EditError.notDivisible(field, lots: indivisible, divisor: divisor)
        }
        guard outOfRange == 0 else { throw EditError.outOfRange(field, lots: outOfRange, limits: limits.range) }
        var changed = 0
        for (i, value) in writes {
            var lot = lots[i]
            field.setNumber(value, on: &lot, base: differenceBase[lot.id])
            if lot != lots[i] {
                lots[i] = lot
                changed += 1
            }
        }
        return Edit.Result(changedLots: changed, skippedLots: skipped)
    }

    private mutating func spreadCost(_ amount: Double, over ids: Set<BrickLink.Lot.ID>, by share: BrickLink.CostShare) throws -> Edit.Result {
        guard amount.isFinite, amount >= 0 else { throw EditError.invalidAmount(amount) }
        func weight(of lot: BrickLink.Lot) -> Double {
            guard lot.quantity > 0 else { return 0 }
            let perItem = switch share {
            case .value: lot.price
            case .weight: lot.weight
            case .quantity: 1.0
            }
            return max(perItem, 0) * Double(lot.quantity)
        }
        let whole = lots.reduce(0) { ids.contains($1.id) ? $0 + weight(of: $1) : $0 }
        guard whole > 0, whole.isFinite else { return Edit.Result() }
        return changeLots(ids) { lot, _ in
            let part = weight(of: lot)
            if part > 0 { lot.cost = amount * part / whole / Double(lot.quantity) }
        }
    }

    private mutating func changeCurrency(to code: String, rate: Double) throws -> Edit.Result {
        let code = code.uppercased()
        guard rate.isFinite, rate > 0, code.count == 3, code.allSatisfy(\.isLetter) else { throw EditError.invalidExchangeRate(code) }
        guard code != currencyCode || rate != 1 || isLegacyCurrency else { return Edit.Result() }
        func convert(_ lot: inout BrickLink.Lot) {
            func scaled(_ amount: Double) -> Double { BrickLink.PricingStrategy.Rounding.exact.round(amount * rate, currencyCode: code) }
            lot.price = scaled(lot.price)
            lot.cost = scaled(lot.cost)
            for tier in lot.tierPrices.indices { lot.tierPrices[tier].price = scaled(lot.tierPrices[tier].price) }
        }
        var changed = 0
        for i in lots.indices {
            let before = lots[i]
            convert(&lots[i])
            if lots[i] != before { changed += 1 }
        }
        for id in differenceBase.keys { convert(&differenceBase[id]!) }
        currencyCode = code
        isLegacyCurrency = false
        return Edit.Result(changedLots: changed, changedInventory: true)
    }

    private mutating func resetDifferenceBase(of ids: Set<BrickLink.Lot.ID>?) -> Edit.Result {
        let before = differenceBase
        guard let ids else {
            resetDifferenceBase()
            return Edit.Result(changedInventory: differenceBase != before)
        }
        let current = Set(lots.map(\.id))
        for lot in lots where ids.contains(lot.id) { differenceBase[lot.id] = lot }
        for id in ids where !current.contains(id) { differenceBase[id] = nil }
        return Edit.Result(changedInventory: differenceBase != before)
    }

    /// A lot about to join the inventory: its own identity (and no store lot id), dated now unless it has a date.
    static func prepareNew(_ lot: BrickLink.Lot) -> BrickLink.Lot {
        var new = lot.duplicated()
        if new.dateAdded == nil { new.dateAdded = .now }
        return new
    }
}
